-- Online card (MPGS Hosted Checkout) columns + settlement helper.
-- SAFE: additive only — no DROP / DELETE / TRUNCATE of data.

alter table public.payment_transactions
  add column if not exists mpgs_session_id text;

alter table public.payment_transactions
  add column if not exists mpgs_success_indicator text;

alter table public.payment_transactions
  add column if not exists mpgs_order_id text;

create index if not exists payment_transactions_mpgs_order_id_idx
  on public.payment_transactions (mpgs_order_id)
  where mpgs_order_id is not null;

-- Settles a verified online-card payment_transactions row.
-- Grocery: marks the order paid (payment_method stays 'visa').
-- Subscription: extends / activates the matching plan for 30 days.
create or replace function public.settle_online_card_payment(
  p_transaction_id uuid,
  p_gateway_txn_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tx public.payment_transactions;
  plan text;
begin
  select * into tx
  from public.payment_transactions t
  where t.id = p_transaction_id
  for update;

  if not found then
    return jsonb_build_object('status', 'unknown_order');
  end if;

  if tx.status = 'success' then
    return jsonb_build_object(
      'transaction_id', tx.id,
      'status', tx.status,
      'order_id', tx.order_id
    );
  end if;

  update public.payment_transactions t
  set status = 'success',
      paymob_transaction_id = coalesce(p_gateway_txn_id, t.paymob_transaction_id),
      paid_at = now(),
      updated_at = now()
  where t.id = tx.id;

  if tx.order_id is not null then
    update public.orders o
    set payment_status = 'paid',
        payment_method = 'visa',
        status = case
          when o.status in ('pending', 'processing', 'new') then 'preparing'
          else o.status
        end,
        updated_at = now()
    where o.id = tx.order_id;
  end if;

  if tx.tier in ('vip', 'prime') then
    plan := case tx.tier when 'vip' then 'pro' else 'prime' end;

    update public.profiles p
    set subscription_plan = plan,
        subscription_expiry =
          case
            when p.subscription_plan = plan and p.subscription_expiry > now()
              then p.subscription_expiry
            else now()
          end + interval '30 days'
    where p.id = tx.user_id;

    if not found then
      insert into public.profiles (id, subscription_plan, subscription_expiry)
      values (tx.user_id, plan, now() + interval '30 days');
    end if;
  end if;

  return jsonb_build_object(
    'transaction_id', tx.id,
    'status', 'success',
    'order_id', tx.order_id
  );
end;
$$;

revoke execute on function public.settle_online_card_payment(uuid, text)
  from public, anon, authenticated;
grant execute on function public.settle_online_card_payment(uuid, text)
  to service_role;

notify pgrst, 'reload schema';
