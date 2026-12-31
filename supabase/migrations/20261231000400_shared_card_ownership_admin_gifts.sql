-- Ethi-Bingo shared card ownership and admin gift foundation.
-- Run once in Supabase SQL Editor after the existing Ethi-Bingo migrations.

create table if not exists public.miniapp_bingo_card_selections (
  room_id integer not null references public.miniapp_bingo_rooms(room_id) on delete cascade,
  round_id bigint not null,
  card_number integer not null check (card_number between 1 and 600),
  user_id uuid not null references auth.users(id) on delete cascade,
  color_index integer not null check (color_index between 0 and 11),
  selected_at timestamptz not null default now(),
  primary key (room_id, round_id, card_number)
);
create index if not exists miniapp_bingo_card_selections_owner_idx
  on public.miniapp_bingo_card_selections(room_id, round_id, user_id);
alter table public.miniapp_bingo_card_selections enable row level security;
drop policy if exists miniapp_card_selections_read on public.miniapp_bingo_card_selections;
create policy miniapp_card_selections_read on public.miniapp_bingo_card_selections
  for select to authenticated using (true);
revoke insert, update, delete on public.miniapp_bingo_card_selections from anon, authenticated;
grant select on public.miniapp_bingo_card_selections to authenticated;

-- The requested list is the player's complete current selection. A row lock
-- serializes concurrent selections so a card can never belong to two players.
create or replace function public.miniapp_bingo_choose(p_room integer,p_user uuid,p_cards jsonb)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_bingo_rooms; v_card integer; v_color integer;
begin
  if jsonb_typeof(p_cards)<>'array' or jsonb_array_length(p_cards)>10 then
    raise exception 'Choose between 0 and 10 cards';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_cards) x
    where coalesce((x->>'number')::integer,0) not between 1 and 600
  ) then raise exception 'Invalid card number'; end if;
  if (select count(distinct (x->>'number')::integer) from jsonb_array_elements(p_cards) x)
     <> jsonb_array_length(p_cards) then raise exception 'Duplicate card in selection'; end if;

  select * into r from public.miniapp_bingo_rooms where room_id=p_room for update;
  if not found or r.status<>'waiting' or (r.starts_at is not null and now()>=r.starts_at) then
    raise exception 'Card selection is closed';
  end if;
  if not exists(select 1 from public.miniapp_bingo_players where room_id=p_room and user_id=p_user) then
    raise exception 'Join the room first';
  end if;

  -- Remove only this player's previous selections, never another player's.
  delete from public.miniapp_bingo_card_selections
    where room_id=p_room and round_id=r.round_id and user_id=p_user
      and card_number not in (
        select (x->>'number')::integer from jsonb_array_elements(p_cards) x
      );

  if exists (
    select 1 from public.miniapp_bingo_card_selections s
    join jsonb_array_elements(p_cards) x on s.card_number=(x->>'number')::integer
    where s.room_id=p_room and s.round_id=r.round_id and s.user_id<>p_user
  ) then raise exception 'One or more cards have already been selected by another player'; end if;

  select color_index into v_color from public.miniapp_bingo_card_selections
   where room_id=p_room and round_id=r.round_id and user_id=p_user limit 1;
  if v_color is null then
    select mod((select count(*)-1 from (
      select user_id from public.miniapp_bingo_players where room_id=p_room
      order by joined_at,user_id
    ) participants where user_id in (
      select user_id from public.miniapp_bingo_players where room_id=p_room
    ) and user_id <= p_user),12) into v_color;
    -- Stable fallback when UUID ordering and join order differ.
    if v_color is null or v_color<0 then v_color:=0; end if;
  end if;

  for v_card in select (x->>'number')::integer from jsonb_array_elements(p_cards) x loop
    insert into public.miniapp_bingo_card_selections(room_id,round_id,card_number,user_id,color_index)
      values(p_room,r.round_id,v_card,p_user,v_color)
      on conflict(room_id,round_id,card_number) do nothing;
    if not exists(select 1 from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id=r.round_id and card_number=v_card and user_id=p_user) then
      raise exception 'Card % was just selected by another player. Choose another card.',v_card;
    end if;
  end loop;

  update public.miniapp_bingo_players p set cards=coalesce((
    select jsonb_agg(x) from jsonb_array_elements(p_cards) x
  ),'[]'::jsonb)
  where p.room_id=p_room and p.user_id=p_user;

  return jsonb_build_object('room_id',p_room,'round_id',r.round_id,
    'selections',(select coalesce(jsonb_agg(jsonb_build_object(
      'card_number',card_number,'user_id',user_id,'color_index',color_index
    ) order by card_number),'[]'::jsonb)
      from public.miniapp_bingo_card_selections
      where room_id=p_room and round_id=r.round_id));
end $$;

-- Append-only wallet ledger for admin gifts.
create table if not exists public.miniapp_wallet_ledger (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  amount numeric(14,2) not null,
  transaction_type text not null check (transaction_type in ('welcome','referral','deposit','withdrawal','admin_gift','game_stake','game_refund','game_prize')),
  reference_id text,
  note text,
  created_at timestamptz not null default now()
);
create index if not exists miniapp_wallet_ledger_user_idx
  on public.miniapp_wallet_ledger(user_id,created_at desc);
alter table public.miniapp_wallet_ledger enable row level security;
drop policy if exists miniapp_wallet_ledger_read_own on public.miniapp_wallet_ledger;
create policy miniapp_wallet_ledger_read_own on public.miniapp_wallet_ledger
  for select to authenticated using (auth.uid()=user_id);
grant select on public.miniapp_wallet_ledger to authenticated;
revoke insert,update,delete on public.miniapp_wallet_ledger from anon,authenticated;

create or replace function public.miniapp_admin_gift(p_user uuid,p_amount numeric,p_note text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_balance numeric;
begin
  if p_amount is null or p_amount<=0 or p_amount>100000 then raise exception 'Gift amount must be between ETB 0.01 and ETB 100,000'; end if;
  update public.miniapp_player_profiles set balance=balance+p_amount
    where user_id=p_user returning balance into v_balance;
  if not found then raise exception 'Player account not found'; end if;
  insert into public.miniapp_wallet_ledger(user_id,amount,transaction_type,note)
    values(p_user,p_amount,'admin_gift',left(coalesce(p_note,'Admin gift'),200));
  return jsonb_build_object('balance',v_balance);
end $$;

revoke all on function public.miniapp_bingo_choose(integer,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.miniapp_bingo_choose(integer,uuid,jsonb) to service_role;
revoke all on function public.miniapp_admin_gift(uuid,numeric,text) from public,anon,authenticated;
grant execute on function public.miniapp_admin_gift(uuid,numeric,text) to service_role;
