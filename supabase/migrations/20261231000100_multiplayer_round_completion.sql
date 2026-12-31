-- Ethi-Bingo multiplayer: reset participants between rounds and finish after all 75 calls.
-- Run after the two existing multiplayer migrations.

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
    delete from public.miniapp_bingo_players where room_id=p_room;
    update public.miniapp_bingo_rooms
      set status='waiting',called_numbers='{}',winners='[]',
          starts_at=null,next_call_at=null,updated_at=now()
      where room_id=p_room;
  end if;

  insert into public.miniapp_bingo_players(room_id,user_id)
    values(p_room,p_user)
    on conflict(room_id,user_id) do nothing;

  update public.miniapp_bingo_rooms
    set starts_at=coalesce(starts_at,now()+interval '30 seconds'),updated_at=now()
    where room_id=p_room and status='waiting';

  return public.miniapp_bingo_state(p_room);
end $$;

create or replace function public.miniapp_bingo_tick(p_room integer)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms; n integer; remaining integer[];
begin
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found then raise exception 'Invalid room'; end if;

  if r.status='waiting' and r.starts_at is not null and now()>=r.starts_at then
    update public.miniapp_bingo_rooms
      set status='running',next_call_at=now(),round_id=round_id+1,updated_at=now()
      where room_id=p_room returning * into r;
  end if;

  if r.status='running' and (r.next_call_at is null or now()>=r.next_call_at)
     and cardinality(r.called_numbers)<75 then
    select array_agg(x) into remaining
      from generate_series(1,75) x where not (x=any(r.called_numbers));
    if coalesce(array_length(remaining,1),0)>0 then
      n:=remaining[1+floor(random()*array_length(remaining,1))::integer];
      update public.miniapp_bingo_rooms
        set called_numbers=array_append(called_numbers,n),
            next_call_at=now()+interval '4 seconds',updated_at=now()
        where room_id=p_room returning * into r;
    end if;
  end if;

  if r.status='running' and cardinality(r.called_numbers)>=75 then
    update public.miniapp_bingo_rooms
      set status='finished',next_call_at=null,updated_at=now()
      where room_id=p_room returning * into r;
  end if;

  return public.miniapp_bingo_state(p_room);
end $$;

revoke all on function public.miniapp_bingo_join(integer,uuid) from public,anon,authenticated;
revoke all on function public.miniapp_bingo_tick(integer) from public,anon,authenticated;
grant execute on function public.miniapp_bingo_join(integer,uuid) to service_role;
grant execute on function public.miniapp_bingo_tick(integer) to service_role;
