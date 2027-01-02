-- Keep the displayed and awarded prize based on the same room-wide card count.
-- Prevent underfunded players from entering or selecting cards in a paid room.
create or replace function public.miniapp_bingo_choose(p_room integer, p_user uuid, p_cards jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  r public.miniapp_bingo_rooms;
  v_color integer;
  v_card integer;
  v_round_id bigint;
  v_balance numeric;
  v_stake numeric;
begin
  if jsonb_typeof(p_cards)<>'array' or jsonb_array_length(p_cards)>10 then
    raise exception 'Choose between 0 and 10 cards';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_cards) x
    where coalesce((x->>'number')::integer,0) not between 1 and 600
       or jsonb_typeof(x->'grid')<>'array'
       or jsonb_array_length(x->'grid')<>5
  ) then raise exception 'Invalid card data'; end if;
  if (select count(distinct (x->>'number')::integer) from jsonb_array_elements(p_cards) x)
     <> jsonb_array_length(p_cards) then raise exception 'Duplicate card in selection'; end if;

  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found or r.status<>'waiting' or (r.starts_at is not null and now()>=r.starts_at) then
    raise exception 'Card selection is closed';
  end if;
  if not exists(select 1 from public.miniapp_bingo_players where room_id=p_room and user_id=p_user) then
    raise exception 'Join the room first';
  end if;

  v_stake := case p_room when 1 then 10 when 2 then 20 when 3 then 25 when 4 then 50
    when 5 then 100 when 6 then 200 when 7 then 500 when 8 then 1000 end;
  select balance into v_balance from public.miniapp_player_profiles where user_id=p_user for update;
  if coalesce(v_balance,0) < jsonb_array_length(p_cards)*v_stake then
    raise exception 'Insufficient wallet balance. Room % requires ETB % per card.',p_room,v_stake;
  end if;

  v_round_id := r.round_id + 1;
  if exists (
    select 1 from public.miniapp_bingo_card_selections s
    join jsonb_array_elements(p_cards) x on s.card_number=(x->>'number')::integer
    where s.room_id=p_room and s.round_id=v_round_id and s.user_id<>p_user
  ) then raise exception 'One or more cards have already been selected by another player'; end if;

  delete from public.miniapp_bingo_card_selections
    where room_id=p_room and round_id=v_round_id and user_id=p_user;

  select mod(count(*)::integer,12) into v_color
    from (select distinct user_id from public.miniapp_bingo_players
      where room_id=p_room and user_id<=p_user) q;

  for v_card in select (x->>'number')::integer from jsonb_array_elements(p_cards) x loop
    insert into public.miniapp_bingo_card_selections(room_id,round_id,card_number,user_id,color_index)
      values(p_room,v_round_id,v_card,p_user,coalesce(v_color,0));
  end loop;

  update public.miniapp_bingo_players p set cards=coalesce(
    (select jsonb_agg(x) from jsonb_array_elements(p_cards) x),'[]'::jsonb)
  where p.room_id=p_room and p.user_id=p_user;

  return jsonb_build_object('room_id',p_room,'round_id',v_round_id,'balance',v_balance,
    'selected_count',jsonb_array_length(p_cards),
    'selections',(select coalesce(jsonb_agg(jsonb_build_object(
      'card_number',card_number,'user_id',user_id,'color_index',color_index
    ) order by card_number),'[]'::jsonb)
      from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id=v_round_id));
end
$function$;

create or replace function public.miniapp_bingo_join(p_room integer, p_user uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  r public.miniapp_bingo_rooms;
  s jsonb;
  v_balance numeric;
  v_stake numeric;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;
  perform public.miniapp_bingo_tick(p_room);
  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if r.status='running' then
    s := public.miniapp_bingo_state(p_room);
    return s || jsonb_build_object('spectator',true);
  end if;
  if r.status='finished' then
    delete from public.miniapp_bingo_players where room_id=p_room;
    update public.miniapp_bingo_rooms
      set status='waiting',called_numbers='{}',winners='[]',
          starts_at=null,next_call_at=null,updated_at=now()
      where room_id=p_room returning * into r;
  end if;

  v_stake := case p_room when 1 then 10 when 2 then 20 when 3 then 25 when 4 then 50
    when 5 then 100 when 6 then 200 when 7 then 500 when 8 then 1000 end;
  select balance into v_balance from public.miniapp_player_profiles where user_id=p_user for update;
  if coalesce(v_balance,0) < v_stake then
    raise exception 'Insufficient wallet balance. Room % requires ETB % to enter.',p_room,v_stake;
  end if;

  insert into public.miniapp_bingo_players(room_id,user_id)
    values(p_room,p_user) on conflict(room_id,user_id) do nothing;
  update public.miniapp_bingo_rooms
    set starts_at=coalesce(starts_at,now()+interval '40 seconds'),updated_at=now()
    where room_id=p_room and status='waiting';
  return public.miniapp_bingo_state(p_room);
end;
$function$;
