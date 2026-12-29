-- Ethi-Bingo multiplayer safety fixes: lock late joins and correct called-number array handling.
create or replace function public.miniapp_bingo_join(p_room integer,p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if r.status='running' then
    raise exception 'A round is already running. Wait until it finishes before joining the next round.';
  end if;
  if r.status='waiting' and r.starts_at is not null and now()>=r.starts_at then
    raise exception 'This round is starting. Wait until it finishes before joining the next round.';
  end if;
  if r.status='finished' then
    update public.miniapp_bingo_rooms set status='waiting',called_numbers='{}',winners='[]',
      starts_at=null,next_call_at=null,updated_at=now() where room_id=p_room;
  end if;
  insert into public.miniapp_bingo_players(room_id,user_id) values(p_room,p_user)
    on conflict(room_id,user_id) do nothing;
  update public.miniapp_bingo_rooms set starts_at=coalesce(starts_at,now()+interval '30 seconds'),
    updated_at=now() where room_id=p_room and status='waiting';
  return public.miniapp_bingo_state(p_room);
end $$;

create or replace function public.miniapp_bingo_claim(p_room integer,p_user uuid,p_card_number integer)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms; c jsonb; g jsonb; marked integer[]; won boolean:=false; i integer;
begin
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found or r.status<>'running' then raise exception 'No active game'; end if;
  select value into c from public.miniapp_bingo_players p, jsonb_array_elements(p.cards) value
   where p.room_id=p_room and p.user_id=p_user and (value->>'number')::integer=p_card_number;
  if c is null then raise exception 'Card not found'; end if;
  g:=c->'grid';
  if jsonb_typeof(g)<>'array' or jsonb_array_length(g)<>5 then raise exception 'Invalid card'; end if;
  -- called_numbers is an integer[], so unnest it (not jsonb_array_elements).
  select array_agg(x) into marked from unnest(r.called_numbers) x;
  for i in 0..4 loop
    if (select bool_and(x#>>'{}'='FREE' or (x#>>'{}')::integer=any(marked))
      from jsonb_array_elements(g->i) x) then won:=true; end if;
    if (select bool_and(x='"FREE"'::jsonb or (x#>>'{}')::integer=any(marked))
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
  -- Four inner corners.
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
