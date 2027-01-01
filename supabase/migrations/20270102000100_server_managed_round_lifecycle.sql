-- Ethi-Bingo: make room progression server-managed, independent of open app sessions.
-- A scheduled database job advances all rooms. Tick catches up every elapsed 4-second slot.

create or replace function public.miniapp_bingo_tick(p_room integer)
returns jsonb
language plpgsql
security definer
set search_path=public
as $$
declare
  r public.miniapp_bingo_rooms;
  n integer;
  remaining integer[];
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;

  select * into r
    from public.miniapp_bingo_rooms
    where room_id=p_room
    for update;

  if not found then raise exception 'Invalid room'; end if;

  if r.status='waiting'
     and r.starts_at is not null
     and now() >= r.starts_at then
    -- A countdown alone never starts a game: at least one player must have
    -- successfully saved a card selection for the next round.
    if exists (
      select 1
      from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id=r.round_id+1
    ) then
      update public.miniapp_bingo_rooms
        set status='running',
            next_call_at=starts_at + interval '3 seconds',
            round_id=round_id+1,
            updated_at=now()
        where room_id=p_room
        returning * into r;
    else
      -- Nobody selected a card. Keep the room open and allow a fresh 40-second
      -- selection window when the next player enters.
      update public.miniapp_bingo_rooms
        set starts_at=null,next_call_at=null,updated_at=now()
        where room_id=p_room
        returning * into r;
    end if;
  end if;

  -- Catch up all calls whose scheduled time has passed. This means closing
  -- every player's app cannot pause or strand a live round.
  if r.status='running' and r.next_call_at is null then
    update public.miniapp_bingo_rooms
      set next_call_at=now(),updated_at=now()
      where room_id=p_room
      returning * into r;
  end if;

  while r.status='running'
        and r.next_call_at is not null
        and r.next_call_at <= now()
        and cardinality(r.called_numbers) < 75
  loop
    select array_agg(x order by x) into remaining
      from generate_series(1,75) x
      where not (x=any(r.called_numbers));

    if coalesce(array_length(remaining,1),0)=0 then
      exit;
    end if;

    n := remaining[1+floor(random()*array_length(remaining,1))::integer];

    update public.miniapp_bingo_rooms
      set called_numbers=array_append(called_numbers,n),
          next_call_at=next_call_at+interval '4 seconds',
          updated_at=now()
      where room_id=p_room
      returning * into r;
  end loop;

  if r.status='running' and cardinality(r.called_numbers)>=75 then
    update public.miniapp_bingo_rooms
      set status='finished',
          next_call_at=null,
          updated_at=now()
      where room_id=p_room
      returning * into r;
  end if;

  return public.miniapp_bingo_state(p_room);
end;
$$;

-- Joining a live room is a spectator operation, never a reason to abort a round.
create or replace function public.miniapp_bingo_join(p_room integer,p_user uuid)
returns jsonb
language plpgsql
security definer
set search_path=public
as $$
declare
  r public.miniapp_bingo_rooms;
  s jsonb;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;

  -- Advance due server-side calls before deciding whether this is a live round.
  perform public.miniapp_bingo_tick(p_room);

  select * into r
    from public.miniapp_bingo_rooms
    where room_id=p_room
    for update;

  if r.status='running' then
    s := public.miniapp_bingo_state(p_room);
    return s || jsonb_build_object('spectator',true);
  end if;

  if r.status='finished' then
    delete from public.miniapp_bingo_players where room_id=p_room;
    update public.miniapp_bingo_rooms
      set status='waiting',
          called_numbers='{}',
          winners='[]',
          starts_at=null,
          next_call_at=null,
          updated_at=now()
      where room_id=p_room
      returning * into r;
  end if;

  insert into public.miniapp_bingo_players(room_id,user_id)
    values(p_room,p_user)
    on conflict(room_id,user_id) do nothing;

  update public.miniapp_bingo_rooms
    set starts_at=coalesce(starts_at,now()+interval '40 seconds'),
        updated_at=now()
    where room_id=p_room and status='waiting';

  return public.miniapp_bingo_state(p_room);
end;
$$;

-- Run the room engine every 4 seconds even when no players have the app open.
-- The first call is scheduled 3 seconds after round start; subsequent calls are 4 seconds apart.
create extension if not exists pg_cron with schema pg_catalog;

create or replace function public.miniapp_bingo_advance_all()
returns void
language plpgsql
security definer
set search_path=public
as $$
declare room_no integer;
begin
  for room_no in 1..8 loop
    perform public.miniapp_bingo_tick(room_no);
  end loop;
end;
$$;

revoke all on function public.miniapp_bingo_advance_all() from public, anon, authenticated;
revoke all on function public.miniapp_bingo_tick(integer) from public, anon, authenticated;
revoke all on function public.miniapp_bingo_join(integer,uuid) from public, anon, authenticated;
grant execute on function public.miniapp_bingo_advance_all() to postgres, service_role;
grant execute on function public.miniapp_bingo_tick(integer) to service_role;
grant execute on function public.miniapp_bingo_join(integer,uuid) to service_role;

do $$
declare old_job record;
begin
  for old_job in
    select jobid from cron.job where jobname='ethi-bingo-room-advance'
  loop
    perform cron.unschedule(old_job.jobid);
  end loop;
end;
$$;

select cron.schedule(
  'ethi-bingo-room-advance',
  '4 seconds',
  'select public.miniapp_bingo_advance_all();'
);
