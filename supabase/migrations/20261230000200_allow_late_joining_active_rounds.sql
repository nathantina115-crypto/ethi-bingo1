-- Ethi-Bingo: allow players to join an active shared round.
-- Existing players retain their cards; a late joiner can add cards and immediately
-- receive the room's current called-number state from miniapp_bingo_state.

create or replace function public.miniapp_bingo_join(p_room integer,p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found then raise exception 'Invalid room'; end if;

  -- A finished round is reset only when the next player joins.
  if r.status='finished' then
    update public.miniapp_bingo_rooms set status='waiting',called_numbers='{}',
      winners='[]',starts_at=null,next_call_at=null,updated_at=now()
      where room_id=p_room;
  end if;

  insert into public.miniapp_bingo_players(room_id,user_id)
    values(p_room,p_user)
    on conflict(room_id,user_id) do nothing;

  -- Start the shared 30-second lobby timer only for a waiting room.
  update public.miniapp_bingo_rooms
    set starts_at=coalesce(starts_at,now()+interval '30 seconds'),updated_at=now()
    where room_id=p_room and status='waiting';

  return public.miniapp_bingo_state(p_room);
end $$;

create or replace function public.miniapp_bingo_choose(p_room integer,p_user uuid,p_cards jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;
  if jsonb_typeof(p_cards)<>'array' or jsonb_array_length(p_cards)<1
     or jsonb_array_length(p_cards)>10 then
    raise exception 'Choose between 1 and 10 cards';
  end if;

  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found or r.status='finished' then
    raise exception 'This round is finished. Join the next round.';
  end if;

  -- Card selection is permitted during a running round so late joiners can play.
  update public.miniapp_bingo_players set cards=p_cards
    where room_id=p_room and user_id=p_user;
  if not found then raise exception 'Join the room first'; end if;

  return public.miniapp_bingo_state(p_room);
end $$;

revoke all on function public.miniapp_bingo_join(integer,uuid) from public, anon, authenticated;
revoke all on function public.miniapp_bingo_choose(integer,uuid,jsonb) from public, anon, authenticated;
grant execute on function public.miniapp_bingo_join(integer,uuid) to service_role;
grant execute on function public.miniapp_bingo_choose(integer,uuid,jsonb) to service_role;
