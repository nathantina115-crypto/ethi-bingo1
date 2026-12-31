-- Ethi-Bingo manual wallet requests with atomic admin processing.
create table if not exists public.miniapp_wallet_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  request_type text not null check (request_type in ('deposit','withdraw')),
  payment_method text not null check (payment_method in ('Telebirr','CBE Birr','M-Pesa','CBE Account')),
  amount numeric(14,2) not null check (amount > 0),
  reference_or_account text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected','paid')),
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  admin_note text
);
create unique index if not exists miniapp_wallet_deposit_reference_unique
  on public.miniapp_wallet_requests(lower(reference_or_account))
  where request_type='deposit';
create index if not exists miniapp_wallet_requests_user_idx
  on public.miniapp_wallet_requests(user_id,created_at desc);
alter table public.miniapp_wallet_requests enable row level security;
drop policy if exists miniapp_wallet_requests_read_own on public.miniapp_wallet_requests;
create policy miniapp_wallet_requests_read_own on public.miniapp_wallet_requests
  for select to authenticated using (auth.uid()=user_id);
revoke all on public.miniapp_wallet_requests from anon,authenticated;
grant select on public.miniapp_wallet_requests to authenticated;

create or replace function public.miniapp_wallet_submit(
  p_user uuid,p_type text,p_method text,p_amount numeric,p_reference text
) returns jsonb
language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_balance numeric;
begin
  if p_type not in ('deposit','withdraw') then raise exception 'Invalid wallet request'; end if;
  if p_method not in ('Telebirr','CBE Birr','M-Pesa','CBE Account') then raise exception 'Invalid payment method'; end if;
  if p_amount is null or p_amount<=0 or p_amount>1000000 then raise exception 'Enter a valid amount'; end if;
  if p_type='withdraw' and p_amount<100 then raise exception 'Minimum withdrawal is ETB 100'; end if;
  if length(trim(coalesce(p_reference,'')))<4 or length(p_reference)>160 then raise exception 'Enter valid transaction or account details'; end if;
  if p_type='deposit' then
    insert into public.miniapp_wallet_requests(user_id,request_type,payment_method,amount,reference_or_account)
    values(p_user,p_type,p_method,p_amount,trim(p_reference)) returning id into v_id;
  else
    update public.miniapp_player_profiles set balance=balance-p_amount
      where user_id=p_user and balance>=p_amount returning balance into v_balance;
    if not found then raise exception 'Insufficient available balance'; end if;
    insert into public.miniapp_wallet_requests(user_id,request_type,payment_method,amount,reference_or_account)
    values(p_user,p_type,p_method,p_amount,trim(p_reference)) returning id into v_id;
  end if;
  return jsonb_build_object('id',v_id,'status','pending');
exception when unique_violation then
  raise exception 'This payment transaction/reference number has already been submitted';
end $$;

create or replace function public.miniapp_wallet_admin_action(p_request uuid,p_action text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r public.miniapp_wallet_requests; v_balance numeric;
begin
  select * into r from public.miniapp_wallet_requests where id=p_request for update;
  if not found then raise exception 'Wallet request not found'; end if;
  if r.request_type='deposit' then
    if r.status<>'pending' then raise exception 'This request has already been processed'; end if;
    if p_action='approve' then
      update public.miniapp_player_profiles set balance=balance+r.amount where user_id=r.user_id returning balance into v_balance;
      update public.miniapp_wallet_requests set status='approved',reviewed_at=now() where id=r.id;
    elsif p_action='reject' then
      update public.miniapp_wallet_requests set status='rejected',reviewed_at=now() where id=r.id;
    else raise exception 'Invalid admin action'; end if;
  else
    if r.status<>'pending' then raise exception 'This request has already been processed'; end if;
    if p_action='paid' then
      update public.miniapp_wallet_requests set status='paid',reviewed_at=now() where id=r.id;
      select balance into v_balance from public.miniapp_player_profiles where user_id=r.user_id;
    elsif p_action='reject' then
      update public.miniapp_player_profiles set balance=balance+r.amount where user_id=r.user_id returning balance into v_balance;
      update public.miniapp_wallet_requests set status='rejected',reviewed_at=now() where id=r.id;
    else raise exception 'For withdrawals use paid or reject'; end if;
  end if;
  return jsonb_build_object('id',r.id,'type',r.request_type,'status',
    case when r.request_type='withdraw' and p_action='paid' then 'paid' else p_action||'d' end,
    'balance',v_balance,'user_id',r.user_id,'amount',r.amount);
end $$;

revoke all on function public.miniapp_wallet_submit(uuid,text,text,numeric,text) from public,anon,authenticated;
revoke all on function public.miniapp_wallet_admin_action(uuid,text) from public,anon,authenticated;
grant execute on function public.miniapp_wallet_submit(uuid,text,text,numeric,text) to service_role;
grant execute on function public.miniapp_wallet_admin_action(uuid,text) to service_role;
