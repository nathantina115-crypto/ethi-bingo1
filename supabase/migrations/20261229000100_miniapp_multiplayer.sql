-- Ethi-Bingo: authoritative shared room state.
-- Additive migration; existing authentication and wallet tables are untouched.
create table if not exists public.miniapp_bingo_rooms (
  room_id integer primary key check (room_id between 1 and 8),
  status text not null default 'waiting' check (status in ('waiting','running','finished')),
  round_id bigint not null default 0,
  starts_at timestamptz,
  next_call_at timestamptz,
  called_numbers integer[] not null default '{}',
  winners jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now()
);
insert into public.miniapp_bingo_rooms(room_id) select generate_series(1,8)
on conflict (room_id) do nothing;

create table if not exists public.miniapp_bingo_players (
  room_id integer not null references public.miniapp_bingo_rooms(room_id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  cards jsonb not null default '[]'::jsonb,
  joined_at timestamptz not null default now(),
  primary key(room_id,user_id)
);
create index if not exists miniapp_bingo_players_user_idx on public.miniapp_bingo_players(user_id);

alter table public.miniapp_bingo_rooms enable row level security;
alter table public.miniapp_bingo_players enable row level security;
drop policy if exists miniapp_rooms_read on public.miniapp_bingo_rooms;
create policy miniapp_rooms_read on public.miniapp_bingo_rooms for select to authenticated using (true);
drop policy if exists miniapp_players_read_own on public.miniapp_bingo_players;
create policy miniapp_players_read_own on public.miniapp_bingo_players for select to authenticated using (auth.uid()=user_id);

-- Only the Edge Function's service-role client can call these SECURITY DEFINER RPCs.
create or replace function public.miniapp_bingo_state(p_room integer)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms; p jsonb;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;
  select * into r from public.miniapp_bingo_rooms where room_id=p_room;
  select coalesce(jsonb_agg(jsonb_build_object('user_id',user_id,'cards',cards,'joined_at',joined_at)), '[]'::jsonb)
    into p from public.miniapp_bingo_players where room_id=p_room;
  return jsonb_build_object('room_id',r.room_id,'status',r.status,'round_id',r.round_id,
    'starts_at',r.starts_at,'next_call_at',r.next_call_at,'called_numbers',r.called_numbers,
    'winners',r.winners,'players',p,'server_time',now());
end $$;

create or replace function public.miniapp_bingo_join(p_room integer,p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if r.status='finished' then
    update public.miniapp_bingo_rooms set status='waiting',called_numbers='{}',winners='[]',
      starts_at=null,next_call_at=null,updated_at=now() where room_id=p_room;
  end if;
  insert into public.miniapp_bingo_players(room_id,user_id) values(p_room,p_user)
    on conflict(room_id,user_id) do nothing;
  select * into r from public.miniapp_bingo_rooms where room_id=p_room;
  if r.status='waiting' then
    update public.miniapp_bingo_rooms set starts_at=coalesce(starts_at,now()+interval '30 seconds'),
      updated_at=now() where room_id=p_room;
  end if;
  return public.miniapp_bingo_state(p_room);
end $$;

create or replace function public.miniapp_bingo_choose(p_room integer,p_user uuid,p_cards jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms;
begin
  if jsonb_typeof(p_cards)<>'array' or jsonb_array_length(p_cards)<1 or jsonb_array_length(p_cards)>10 then
    raise exception 'Choose between 1 and 10 cards';
  end if;
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found or r.status<>'waiting' or (r.starts_at is not null and now()>=r.starts_at) then
    raise exception 'Card selection is closed';
  end if;
  update public.miniapp_bingo_players set cards=p_cards where room_id=p_room and user_id=p_user;
  if not found then raise exception 'Join the room first'; end if;
  return public.miniapp_bingo_state(p_room);
end $$;

-- A single server-side tick advances a room. Concurrent calls are serialized by row lock.
create or replace function public.miniapp_bingo_tick(p_room integer)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms; n integer; remaining integer[];
begin
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found then raise exception 'Invalid room'; end if;
  if r.status='waiting' and r.starts_at is not null and now()>=r.starts_at then
    update public.miniapp_bingo_rooms set status='running',next_call_at=now(),round_id=round_id+1,updated_at=now()
      where room_id=p_room returning * into r;
  end if;
  if r.status='running' and (r.next_call_at is null or now()>=r.next_call_at) and cardinality(r.called_numbers)<75 then
    select array_agg(x) into remaining from generate_series(1,75) x where not (x=any(r.called_numbers));
    if coalesce(array_length(remaining,1),0)>0 then
      n:=remaining[1+floor(random()*array_length(remaining,1))::integer];
      update public.miniapp_bingo_rooms set called_numbers=array_append(called_numbers,n),
        next_call_at=now()+interval '4 seconds',updated_at=now() where room_id=p_room returning * into r;
    end if;
  end if;
  return public.miniapp_bingo_state(p_room);
end $$;

create or replace function public.miniapp_bingo_claim(p_room integer,p_user uuid,p_card_number integer)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms; c jsonb; g jsonb; marked integer[]; won boolean:=false; i integer; j integer;
begin
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found or r.status<>'running' then raise exception 'No active game'; end if;
  select value into c from public.miniapp_bingo_players p, jsonb_array_elements(p.cards) value
   where p.room_id=p_room and p.user_id=p_user and (value->>'number')::integer=p_card_number;
  if c is null then raise exception 'Card not found'; end if;
  g:=c->'grid';
  if jsonb_typeof(g)<>'array' or jsonb_array_length(g)<>5 then raise exception 'Invalid card'; end if;
  select array_agg((v#>>'{}')::integer) into marked
    from jsonb_array_elements(r.called_numbers) v;
  -- Validate any complete row, column, diagonal, inner corners, or outer corners.
  for i in 0..4 loop
    if (select bool_and(x#>>'{}'='FREE' or (x#>>'{}')::integer=any(marked))
      from jsonb_array_elements(g->i) x) then won:=true; end if;
    if (select bool_and(x='FREE' or (x#>>'{}')::integer=any(marked))
      from (select g->0->i x union all select g->1->i union all select g->2->i union all select g->3->i union all select g->4->i) q) then won:=true; end if;
  end loop;
  if ((g->0->0='"FREE"'::jsonb or (g->0->0#>>'{}')::integer=any(marked)) and
      (g->1->1='"FREE"'::jsonb or (g->1->1#>>'{}')::integer=any(marked)) and
      (g->2->2='"FREE"'::jsonb or (g->2->2#>>'{}')::integer=any(marked)) and
      (g->3->3='"FREE"'::jsonb or (g->3->3#>>'{}')::integer=any(marked)) and
      (g->4->4='"FREE"'::jsonb or (g->4->4#>>'{}')::integer=any(marked))) then won:=true; end if;
  if ((g->0->4='"FREE"'::jsonb or (g->0->4#>>'{}')::integer=any(marked)) and
      (g->1->3='"FREE"'::jsonb or (g->1->3#>>'{}')::integer=any(marked)) and
      (g->2->2='"FREE"'::jsonb or (g->2->2#>>'{}')::integer=any(marked)) and
      (g->3->1='"FREE"'::jsonb or (g->3->1#>>'{}')::integer=any(marked)) and
      (g->4->0='"FREE"'::jsonb or (g->4->0#>>'{}')::integer=any(marked))) then won:=true; end if;
  -- Four inner corners: positions (1,1), (1,3), (3,1), (3,3).
  if ((g->1->1#>>'{}'='FREE' or (g->1->1#>>'{}')::integer=any(marked)) and
      (g->1->3#>>'{}'='FREE' or (g->1->3#>>'{}')::integer=any(marked)) and
      (g->3->1#>>'{}'='FREE' or (g->3->1#>>'{}')::integer=any(marked)) and
      (g->3->3#>>'{}'='FREE' or (g->3->3#>>'{}')::integer=any(marked))) then won:=true; end if;
  -- Four outer corners.
  if ((g->0->0#>>'{}'='FREE' or (g->0->0#>>'{}')::integer=any(marked)) and
      (g->0->4#>>'{}'='FREE' or (g->0->4#>>'{}')::integer=any(marked)) and
      (g->4->0#>>'{}'='FREE' or (g->4->0#>>'{}')::integer=any(marked)) and
      (g->4->4#>>'{}'='FREE' or (g->4->4#>>'{}')::integer=any(marked))) then won:=true; end if;
  if won then
    update public.miniapp_bingo_rooms set status='finished',
      winners=winners||jsonb_build_array(jsonb_build_object('user_id',p_user,'card_number',p_card_number)),
      updated_at=now() where room_id=p_room;
  end if;
  return public.miniapp_bingo_state(p_room);
end $$;

revoke all on function public.miniapp_bingo_state(integer) from public, anon, authenticated;
revoke all on function public.miniapp_bingo_join(integer,uuid) from public, anon, authenticated;
revoke all on function public.miniapp_bingo_choose(integer,uuid,jsonb) from public, anon, authenticated;
revoke all on function public.miniapp_bingo_tick(integer) from public, anon, authenticated;
revoke all on function public.miniapp_bingo_claim(integer,uuid,integer) from public, anon, authenticated;
grant execute on function public.miniapp_bingo_state(integer) to service_role;
grant execute on function public.miniapp_bingo_join(integer,uuid) to service_role;
grant execute on function public.miniapp_bingo_choose(integer,uuid,jsonb) to service_role;
grant execute on function public.miniapp_bingo_tick(integer) to service_role;
grant execute on function public.miniapp_bingo_claim(integer,uuid,integer) to service_role;
