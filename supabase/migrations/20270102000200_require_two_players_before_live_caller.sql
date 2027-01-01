-- Require two distinct players with selected cards before a room can enter the live caller.
-- A single player may select cards, but the room stays in the 40-second/open state
-- until a second distinct account has selected at least one card.

create or replace function public.miniapp_bingo_tick(p_room integer)
returns jsonb
language plpgsql
security definer
set search_path=public
as $$
declare
  r public.miniapp_bingo_rooms;
  n integer;
  selected_players integer;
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
    -- Count distinct accounts, not cards: one account selecting many cards
    -- still counts as one player and cannot start the live caller alone.
    select count(distinct user_id)::integer into selected_players
      from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id=r.round_id+1;

    if selected_players >= 2 then
      update public.miniapp_bingo_rooms
        set status='running',
            next_call_at=starts_at + interval '3 seconds',
            round_id=round_id+1,
            updated_at=now()
        where room_id=p_room
        returning * into r;
    else
      -- Keep the room open. The first player's saved selection remains available
      -- while a fresh 40-second window starts when another player joins.
      update public.miniapp_bingo_rooms
        set starts_at=null,next_call_at=null,updated_at=now()
        where room_id=p_room
        returning * into r;
    end if;
  end if;

  -- Catch up all calls whose scheduled time has passed, even if clients close.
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

revoke all on function public.miniapp_bingo_tick(integer) from public, anon, authenticated;
grant execute on function public.miniapp_bingo_tick(integer) to service_role;
