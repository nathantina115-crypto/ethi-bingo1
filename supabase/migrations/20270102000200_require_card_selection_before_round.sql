-- Ethi-Bingo: only start a live round after at least one card was selected
-- during the server-authoritative 40-second selection window.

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
  selected_count integer;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;

  select * into r
    from public.miniapp_bingo_rooms
    where room_id=p_room
    for update;

  if not found then raise exception 'Invalid room'; end if;

  -- The 40-second window closes on the server. Start only if at least one
  -- card was selected for the upcoming round; otherwise reopen the room.
  if r.status='waiting'
     and r.starts_at is not null
     and now() >= r.starts_at then
    select count(*) into selected_count
      from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id=r.round_id+1;

    if selected_count > 0 then
      update public.miniapp_bingo_rooms
        set status='running',
            next_call_at=starts_at + interval '3 seconds',
            round_id=round_id+1,
            updated_at=now()
        where room_id=p_room
        returning * into r;
    else
      update public.miniapp_bingo_rooms
        set starts_at=null,
            next_call_at=null,
            updated_at=now()
        where room_id=p_room
        returning * into r;
    end if;
  end if;

  -- Catch up elapsed calls using server time, even when all players close the app.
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

  -- First catch up the room. A running round is spectator-only for late joiners.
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
    delete from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id<=r.round_id;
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

  -- Only the first entrant opens the shared 40-second selection window.
  update public.miniapp_bingo_rooms
    set starts_at=coalesce(starts_at,now()+interval '40 seconds'),
        updated_at=now()
    where room_id=p_room and status='waiting';

  return public.miniapp_bingo_state(p_room);
end;
$$;

-- Preserve the restricted server-only execution model.
revoke all on function public.miniapp_bingo_tick(integer) from public, anon, authenticated;
revoke all on function public.miniapp_bingo_join(integer,uuid) from public, anon, authenticated;
grant execute on function public.miniapp_bingo_tick(integer) to service_role;
grant execute on function public.miniapp_bingo_join(integer,uuid) to service_role;
