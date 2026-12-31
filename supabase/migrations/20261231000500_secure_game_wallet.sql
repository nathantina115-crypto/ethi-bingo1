-- Secure server-side game wallet: card stakes, refunds, and one-time prize payouts.
-- Run this additive migration once in Supabase SQL Editor.

create unique index if not exists miniapp_wallet_game_prize_once
  on public.miniapp_wallet_ledger(transaction_type, reference_id)
  where transaction_type = 'game_prize' and reference_id is not null;

create or replace function public.miniapp_bingo_choose(p_room integer,p_user uuid,p_cards jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
  r public.miniapp_bingo_rooms;
  v_stake numeric;
  v_old_count integer;
  v_new_count integer;
  v_add integer;
  v_remove integer;
  v_balance numeric;
  v_card integer;
  v_color integer;
  v_round_id bigint;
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

  v_round_id := v_round_id + 1; -- selections belong to the round that starts after this waiting period
  v_stake := case p_room when 1 then 10 when 2 then 20 when 3 then 25 when 4 then 50
    when 5 then 100 when 6 then 200 when 7 then 500 when 8 then 1000 end;
  select count(*) into v_old_count from public.miniapp_bingo_card_selections
    where room_id=p_room and round_id=v_round_id and user_id=p_user;
  v_new_count := jsonb_array_length(p_cards);
  v_add := (select count(*) from jsonb_array_elements(p_cards) x
    where not exists(select 1 from public.miniapp_bingo_card_selections s
      where s.room_id=p_room and s.round_id=v_round_id and s.user_id=p_user
        and s.card_number=(x->>'number')::integer));
  v_remove := (select count(*) from public.miniapp_bingo_card_selections s
    where s.room_id=p_room and s.round_id=v_round_id and s.user_id=p_user
      and not exists(select 1 from jsonb_array_elements(p_cards) x
        where (x->>'number')::integer=s.card_number));

  if exists (
    select 1 from public.miniapp_bingo_card_selections s
    join jsonb_array_elements(p_cards) x on s.card_number=(x->>'number')::integer
    where s.room_id=p_room and s.round_id=v_round_id and s.user_id<>p_user
  ) then raise exception 'One or more cards have already been selected by another player'; end if;

  if v_add>0 then
    update public.miniapp_player_profiles
      set balance=balance-(v_add*v_stake)
      where user_id=p_user and balance >= (v_add*v_stake)
      returning balance into v_balance;
    if not found then raise exception 'Insufficient wallet balance for selected cards'; end if;
    insert into public.miniapp_wallet_ledger(user_id,amount,transaction_type,reference_id,note)
      values(p_user,-(v_add*v_stake),'game_stake',
        'stake:'||p_room||':'||v_round_id||':'||gen_random_uuid()::text,
        'Card stake for room '||p_room);
  end if;

  if v_remove>0 then
    update public.miniapp_player_profiles set balance=balance+(v_remove*v_stake)
      where user_id=p_user returning balance into v_balance;
    insert into public.miniapp_wallet_ledger(user_id,amount,transaction_type,reference_id,note)
      values(p_user,(v_remove*v_stake),'game_refund',
        'refund:'||p_room||':'||v_round_id||':'||gen_random_uuid()::text,
        'Unselected card refund for room '||p_room);
  end if;

  delete from public.miniapp_bingo_card_selections
    where room_id=p_room and round_id=v_round_id and user_id=p_user;
  select color_index into v_color from public.miniapp_bingo_card_selections
    where room_id=p_room and round_id=v_round_id and user_id=p_user limit 1;
  if v_color is null then
    select mod(count(*)::integer,12) into v_color
      from (select distinct user_id from public.miniapp_bingo_players
        where room_id=p_room and user_id<=p_user) q;
  end if;
  for v_card in select (x->>'number')::integer from jsonb_array_elements(p_cards) x loop
    insert into public.miniapp_bingo_card_selections(room_id,round_id,card_number,user_id,color_index)
      values(p_room,v_round_id,v_card,p_user,coalesce(v_color,0));
  end loop;

  update public.miniapp_bingo_players p set cards=coalesce((
    select jsonb_agg(x) from jsonb_array_elements(p_cards) x
  ),'[]'::jsonb)
  where p.room_id=p_room and p.user_id=p_user;

  select balance into v_balance from public.miniapp_player_profiles where user_id=p_user;
  return jsonb_build_object('room_id',p_room,'round_id',v_round_id,'balance',v_balance,
    'selected_count',v_new_count,
    'selections',(select coalesce(jsonb_agg(jsonb_build_object(
      'card_number',card_number,'user_id',user_id,'color_index',color_index
    ) order by card_number),'[]'::jsonb)
      from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id=v_round_id));
end $$;

create or replace function public.miniapp_bingo_claim_and_pay(p_room integer,p_user uuid,p_card_number integer)
returns jsonb language plpgsql security definer set search_path=public as $$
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
    select coalesce(sum(jsonb_array_length(cards)),0)::integer into v_total_cards
      from public.miniapp_bingo_players where room_id=p_room;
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
end $$;

revoke all on function public.miniapp_bingo_choose(integer,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.miniapp_bingo_choose(integer,uuid,jsonb) to service_role;
revoke all on function public.miniapp_bingo_claim_and_pay(integer,uuid,integer) from public,anon,authenticated;
grant execute on function public.miniapp_bingo_claim_and_pay(integer,uuid,integer) to service_role;
