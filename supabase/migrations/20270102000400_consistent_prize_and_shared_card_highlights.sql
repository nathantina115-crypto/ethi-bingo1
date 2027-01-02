-- Use one canonical round-card count for the displayed prize and the payout.
-- Expose shared card selections to clients so occupied cards can be highlighted.
create or replace function public.miniapp_bingo_state(p_room integer)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  r public.miniapp_bingo_rooms;
  p jsonb;
  s jsonb;
  v_round bigint;
  v_total_cards integer;
  v_stake numeric;
begin
  if p_room < 1 or p_room > 8 then raise exception 'Invalid room'; end if;
  select * into r from public.miniapp_bingo_rooms where room_id=p_room;
  if not found then raise exception 'Invalid room'; end if;
  v_round := case when r.status='running' or r.status='finished' then r.round_id else r.round_id+1 end;
  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id',user_id,'cards',cards,'joined_at',joined_at
  ) order by joined_at),'[]'::jsonb)
  into p from public.miniapp_bingo_players where room_id=p_room;

  select count(*)::integer,
    coalesce(jsonb_agg(jsonb_build_object(
      'card_number',card_number,'user_id',user_id,'color_index',color_index
    ) order by card_number),'[]'::jsonb)
  into v_total_cards,s
  from public.miniapp_bingo_card_selections
  where room_id=p_room and round_id=v_round;

  v_stake := case p_room when 1 then 10 when 2 then 20 when 3 then 25 when 4 then 50
    when 5 then 100 when 6 then 200 when 7 then 500 when 8 then 1000 end;

  return jsonb_build_object(
    'room_id',r.room_id,'status',r.status,'round_id',r.round_id,
    'starts_at',r.starts_at,'next_call_at',r.next_call_at,
    'called_numbers',r.called_numbers,'winners',r.winners,
    'players',p,'server_time',now(),
    'total_cards',v_total_cards,'stake_per_card',v_stake,
    'prize_pool',round(v_total_cards*v_stake*0.60,2),
    'selections',s
  );
end
$function$;

create or replace function public.miniapp_bingo_claim_and_pay(p_room integer, p_user uuid, p_card_number integer)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_state jsonb;
  v_room public.miniapp_bingo_rooms;
  v_total_cards integer;
  v_stake numeric;
  v_prize numeric;
  v_balance numeric;
  v_reference text;
begin
  select * into v_room from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found or v_room.status<>'running' then raise exception 'No active game'; end if;

  v_state := public.miniapp_bingo_claim(p_room,p_user,p_card_number);
  select * into v_room from public.miniapp_bingo_rooms where room_id=p_room;
  if v_room.status='finished' and exists (
    select 1 from jsonb_array_elements(v_room.winners) w
    where w->>'user_id'=p_user::text and (w->>'card_number')::integer=p_card_number
  ) then
    select count(*)::integer into v_total_cards
      from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id=v_room.round_id;
    v_stake := case p_room when 1 then 10 when 2 then 20 when 3 then 25 when 4 then 50
      when 5 then 100 when 6 then 200 when 7 then 500 when 8 then 1000 end;
    v_prize := round(v_total_cards*v_stake*0.60,2);
    v_reference := 'prize:'||p_room||':'||v_room.round_id||':'||p_user::text;
    if v_prize>0 then
      insert into public.miniapp_wallet_ledger(user_id,amount,transaction_type,reference_id,note)
        values(p_user,v_prize,'game_prize',v_reference,'Bingo prize for room '||p_room)
        on conflict (transaction_type,reference_id)
          where transaction_type='game_prize' and reference_id is not null do nothing;
      if found then
        update public.miniapp_player_profiles set balance=balance+v_prize
          where user_id=p_user returning balance into v_balance;
      else
        select balance into v_balance from public.miniapp_player_profiles where user_id=p_user;
      end if;
    end if;
    return jsonb_build_object('state',public.miniapp_bingo_state(p_room),
      'prize',v_prize,'balance',v_balance,'paid',true);
  end if;
  return jsonb_build_object('state',v_state,'prize',0,'paid',false);
end
$function$;

-- A room must not accept a new paid entry below its per-card stake.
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
