-- Official Loyalty: 1% cashback model
--   Earn:  1 EGP eligible spend = 1 point (floor)
--   Redeem: 100 points = 1 EGP (min 2,500 pts = 25 EGP)
--   Award only on completed/delivered; refund redeem on cancel.
-- Safe to re-run (IF NOT EXISTS / CREATE OR REPLACE).

-- ---------------------------------------------------------------------------
-- Settings (admin-editable)
-- ---------------------------------------------------------------------------

create table if not exists public.loyalty_settings (
  id integer primary key default 1 check (id = 1),
  points_per_egp_earn integer not null default 1
    check (points_per_egp_earn > 0),
  points_per_egp_redeem integer not null default 100
    check (points_per_egp_redeem > 0),
  min_redeem_points integer not null default 2500
    check (min_redeem_points > 0),
  points_expire_months integer not null default 12
    check (points_expire_months > 0),
  updated_at timestamptz not null default now()
);

insert into public.loyalty_settings (id)
values (1)
on conflict (id) do nothing;

alter table public.loyalty_settings enable row level security;

drop policy if exists "loyalty_settings_select" on public.loyalty_settings;
create policy "loyalty_settings_select"
  on public.loyalty_settings
  for select to authenticated
  using (true);

drop policy if exists "loyalty_settings_admin_update" on public.loyalty_settings;
create policy "loyalty_settings_admin_update"
  on public.loyalty_settings
  for update to authenticated
  using (public.is_admin() or public.has_permission('manage_system'))
  with check (public.is_admin() or public.has_permission('manage_system'));

grant select on public.loyalty_settings to authenticated;
grant update on public.loyalty_settings to authenticated;

-- ---------------------------------------------------------------------------
-- Ledger
-- ---------------------------------------------------------------------------

create table if not exists public.loyalty_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  order_id uuid references public.orders (id) on delete set null,
  type text not null
    check (type in ('earn', 'redeem', 'refund', 'adjust', 'expire')),
  points integer not null check (points <> 0),
  egp_value numeric(12, 3),
  expires_at timestamptz,
  note text,
  created_at timestamptz not null default now()
);

create index if not exists loyalty_transactions_user_created_idx
  on public.loyalty_transactions (user_id, created_at desc);

create unique index if not exists loyalty_transactions_earn_order_uidx
  on public.loyalty_transactions (order_id)
  where type = 'earn' and order_id is not null;

create unique index if not exists loyalty_transactions_redeem_order_uidx
  on public.loyalty_transactions (order_id)
  where type = 'redeem' and order_id is not null;

create unique index if not exists loyalty_transactions_refund_order_uidx
  on public.loyalty_transactions (order_id)
  where type = 'refund' and order_id is not null;

alter table public.loyalty_transactions enable row level security;

drop policy if exists "loyalty_transactions_select_own"
  on public.loyalty_transactions;
create policy "loyalty_transactions_select_own"
  on public.loyalty_transactions
  for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

revoke insert, update, delete on public.loyalty_transactions
  from anon, authenticated;
grant select on public.loyalty_transactions to authenticated;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'loyalty_transactions'
  ) then
    alter publication supabase_realtime add table public.loyalty_transactions;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Orders columns
-- ---------------------------------------------------------------------------

alter table public.orders
  add column if not exists points_earned integer not null default 0,
  add column if not exists points_redeemed integer not null default 0,
  add column if not exists points_discount numeric(12, 3) not null default 0,
  add column if not exists loyalty_points_awarded boolean not null default false;

comment on column public.orders.points_earned is
  'Points credited on completion (1 EGP eligible = 1 point).';
comment on column public.orders.points_redeemed is
  'Points deducted at checkout / till for this order.';
comment on column public.orders.points_discount is
  'EGP discount from redeemed points (points_redeemed / points_per_egp_redeem).';
comment on column public.orders.loyalty_points_awarded is
  'True after the completion earn credit ran once (idempotent).';

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

create or replace function public.loyalty_get_settings()
returns public.loyalty_settings
language sql
stable
security definer
set search_path = public
as $$
  select * from public.loyalty_settings where id = 1;
$$;

revoke all on function public.loyalty_get_settings() from public, anon;
grant execute on function public.loyalty_get_settings() to authenticated;

create or replace function public._loyalty_credit_points(
  p_user_id uuid,
  p_points integer,
  p_type text default 'earn',
  p_order_id uuid default null,
  p_egp_value numeric default null,
  p_note text default null,
  p_set_expiry boolean default true
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_settings public.loyalty_settings;
  v_expires timestamptz;
begin
  if p_user_id is null or p_points is null or p_points = 0 then
    return;
  end if;
  if p_type is null or p_type not in ('earn', 'redeem', 'refund', 'adjust', 'expire') then
    raise exception 'invalid_loyalty_type' using errcode = '22023';
  end if;

  select * into v_settings from public.loyalty_settings where id = 1;
  if p_set_expiry and p_type in ('earn', 'refund', 'adjust') and p_points > 0 then
    v_expires := now() + make_interval(months => coalesce(v_settings.points_expire_months, 12));
  else
    v_expires := null;
  end if;

  update public.profiles
  set loyalty_points = greatest(0, coalesce(loyalty_points, 0) + p_points)
  where id = p_user_id;

  insert into public.loyalty_transactions (
    user_id, order_id, type, points, egp_value, expires_at, note
  ) values (
    p_user_id,
    p_order_id,
    p_type,
    p_points,
    p_egp_value,
    v_expires,
    p_note
  );
end;
$$;

-- Keep legacy 2-arg signature for older callers (games awards, etc.).
create or replace function public._loyalty_credit_points(
  p_user_id uuid,
  p_points integer
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public._loyalty_credit_points(
    p_user_id, p_points, 'adjust', null, null, 'legacy credit', true
  );
end;
$$;

revoke all on function public._loyalty_credit_points(uuid, integer)
  from public, anon, authenticated;
revoke all on function public._loyalty_credit_points(uuid, integer, text, uuid, numeric, text, boolean)
  from public, anon, authenticated;

create or replace function public.loyalty_eligible_amount(p_order public.orders)
returns numeric
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_delivery numeric := coalesce(p_order.delivery_fee, 0);
  v_discount numeric := coalesce(p_order.points_discount, 0);
  v_eligible numeric;
begin
  if p_order.fujitsu_invoice_total is not null then
    -- Billed items net: invoice total minus delivery, then exclude points discount.
    v_eligible := coalesce(p_order.fujitsu_invoice_total, 0) - v_delivery - v_discount;
  else
    -- total_amount is payable (already net of points_discount).
    v_eligible := coalesce(p_order.total_amount, 0) - v_delivery;
  end if;
  if v_eligible is null or v_eligible < 0 then
    return 0;
  end if;
  return v_eligible;
end;
$$;

revoke all on function public.loyalty_eligible_amount(public.orders)
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Award on completed / delivered (replaces fixed +10 base reward)
-- ---------------------------------------------------------------------------

create or replace function public.loyalty_on_order_delivered()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_week_key text;
  v_week_start timestamptz;
  v_week_end timestamptz;
  v_week_count integer;
  v_weekly_bonus integer := 100;
  v_campaign record;
  v_campaign_count integer;
  v_inserted integer;
  v_settings public.loyalty_settings;
  v_eligible numeric;
  v_points integer;
begin
  if tg_op <> 'UPDATE' then
    return new;
  end if;

  if new.user_id is null then
    return new;
  end if;

  if new.status is distinct from 'delivered'
     and new.status is distinct from 'completed' then
    return new;
  end if;

  -- Idempotent completion award (1% cashback).
  if not coalesce(new.loyalty_points_awarded, false) then
    select * into v_settings from public.loyalty_settings where id = 1;
    v_eligible := public.loyalty_eligible_amount(new);
    v_points := floor(v_eligible * coalesce(v_settings.points_per_egp_earn, 1))::integer;
    if v_points < 0 then
      v_points := 0;
    end if;

    if v_points > 0 then
      begin
        insert into public.loyalty_transactions (
          user_id, order_id, type, points, egp_value, expires_at, note
        ) values (
          new.user_id,
          new.id,
          'earn',
          v_points,
          v_eligible,
          now() + make_interval(months => coalesce(v_settings.points_expire_months, 12)),
          'كسب نقاط من طلب مكتمل'
        );

        update public.profiles
        set loyalty_points = coalesce(loyalty_points, 0) + v_points
        where id = new.user_id;

        insert into public.loyalty_order_awards (order_id, user_id, points)
        values (new.id, new.user_id, v_points)
        on conflict (order_id) do update
          set points = excluded.points;
      exception
        when unique_violation then
          -- Already ledgered for this order.
          null;
      end;
    end if;

    update public.orders
    set
      points_earned = v_points,
      loyalty_points_awarded = true
    where id = new.id
      and coalesce(loyalty_points_awarded, false) = false;

    new.points_earned := v_points;
    new.loyalty_points_awarded := true;
  end if;

  -- Weekly bonus (+100) when 4+ completed orders this ISO week (unchanged).
  if old.status is distinct from 'delivered'
     and old.status is distinct from 'completed' then
    v_week_key := to_char(timezone('utc', now()), 'IYYY-IW');
    v_week_start := date_trunc('week', timezone('utc', now()));
    v_week_end := v_week_start + interval '1 week';

    select count(*)::integer into v_week_count
    from public.orders o
    where o.user_id = new.user_id
      and o.status in ('delivered', 'completed')
      and (
        o.id = new.id
        or (
          coalesce(o.updated_at, o.created_at) >= v_week_start
          and coalesce(o.updated_at, o.created_at) < v_week_end
        )
      );

    if v_week_count > 3 then
      insert into public.loyalty_weekly_awards (user_id, week_key)
      values (new.user_id, v_week_key)
      on conflict (user_id, week_key) do nothing;
      get diagnostics v_inserted = row_count;
      if v_inserted > 0 then
        perform public._loyalty_credit_points(
          new.user_id, v_weekly_bonus, 'adjust', new.id, null,
          'مكافأة أسبوعية (4 طلبات+)', true
        );
      end if;
    end if;

    for v_campaign in
      select *
      from public.loyalty_campaigns c
      where c.is_active
        and now() between c.start_date and c.end_date
    loop
      select count(*)::integer into v_campaign_count
      from public.orders o
      where o.user_id = new.user_id
        and o.status in ('delivered', 'completed')
        and (
          o.id = new.id
          or (
            coalesce(o.updated_at, o.created_at) >= v_campaign.start_date
            and coalesce(o.updated_at, o.created_at) <= v_campaign.end_date
          )
        );

      if v_campaign_count >= v_campaign.required_orders then
        insert into public.loyalty_campaign_awards (campaign_id, user_id)
        values (v_campaign.id, new.user_id)
        on conflict (campaign_id, user_id) do nothing;
        get diagnostics v_inserted = row_count;
        if v_inserted > 0 then
          perform public._loyalty_credit_points(
            new.user_id, v_campaign.points_reward, 'adjust', new.id, null,
            'حملة: ' || v_campaign.title, true
          );
        end if;
      end if;
    end loop;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_loyalty_on_order_delivered on public.orders;
create trigger trg_loyalty_on_order_delivered
  after update of status on public.orders
  for each row
  execute function public.loyalty_on_order_delivered();

-- Also re-evaluate earn when invoice total arrives after completion.
create or replace function public.loyalty_on_invoice_total_update()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_settings public.loyalty_settings;
  v_eligible numeric;
  v_points integer;
  v_delta integer;
begin
  if tg_op <> 'UPDATE' then
    return new;
  end if;
  if new.user_id is null then
    return new;
  end if;
  if new.status is distinct from 'delivered'
     and new.status is distinct from 'completed' then
    return new;
  end if;
  if new.fujitsu_invoice_total is not distinct from old.fujitsu_invoice_total then
    return new;
  end if;
  if new.fujitsu_invoice_total is null then
    return new;
  end if;

  select * into v_settings from public.loyalty_settings where id = 1;
  v_eligible := public.loyalty_eligible_amount(new);
  v_points := floor(v_eligible * coalesce(v_settings.points_per_egp_earn, 1))::integer;
  if v_points < 0 then
    v_points := 0;
  end if;

  if not coalesce(new.loyalty_points_awarded, false) then
    -- First award via invoice path.
    if v_points > 0 then
      begin
        insert into public.loyalty_transactions (
          user_id, order_id, type, points, egp_value, expires_at, note
        ) values (
          new.user_id, new.id, 'earn', v_points, v_eligible,
          now() + make_interval(months => coalesce(v_settings.points_expire_months, 12)),
          'كسب نقاط من فاتورة فوجيتسو'
        );
        update public.profiles
        set loyalty_points = coalesce(loyalty_points, 0) + v_points
        where id = new.user_id;
      exception when unique_violation then
        null;
      end;
    end if;
    update public.orders
    set points_earned = v_points, loyalty_points_awarded = true
    where id = new.id;
    return new;
  end if;

  -- Already awarded: top-up or claw back delta when billed total differs.
  v_delta := v_points - coalesce(new.points_earned, 0);
  if v_delta = 0 then
    return new;
  end if;

  update public.profiles
  set loyalty_points = greatest(0, coalesce(loyalty_points, 0) + v_delta)
  where id = new.user_id;

  insert into public.loyalty_transactions (
    user_id, order_id, type, points, egp_value, expires_at, note
  ) values (
    new.user_id,
    new.id,
    'adjust',
    v_delta,
    v_eligible,
    case when v_delta > 0 then
      now() + make_interval(months => coalesce(v_settings.points_expire_months, 12))
    else null end,
    'تعديل نقاط حسب فاتورة فوجيتسو'
  );

  update public.orders
  set points_earned = v_points
  where id = new.id;

  update public.loyalty_order_awards
  set points = v_points
  where order_id = new.id;

  return new;
end;
$$;

drop trigger if exists trg_loyalty_on_invoice_total on public.orders;
create trigger trg_loyalty_on_invoice_total
  after update of fujitsu_invoice_total on public.orders
  for each row
  execute function public.loyalty_on_invoice_total_update();

-- ---------------------------------------------------------------------------
-- Cancel → refund redeemed points
-- ---------------------------------------------------------------------------

create or replace function public.loyalty_on_order_cancelled()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_points integer;
  v_settings public.loyalty_settings;
begin
  if tg_op <> 'UPDATE' then
    return new;
  end if;
  if new.status is distinct from 'cancelled' then
    return new;
  end if;
  if old.status is not distinct from 'cancelled' then
    return new;
  end if;
  if new.user_id is null then
    return new;
  end if;

  v_points := coalesce(new.points_redeemed, 0);
  if v_points <= 0 then
    return new;
  end if;

  select * into v_settings from public.loyalty_settings where id = 1;

  begin
    insert into public.loyalty_transactions (
      user_id, order_id, type, points, egp_value, expires_at, note
    ) values (
      new.user_id,
      new.id,
      'refund',
      v_points,
      coalesce(new.points_discount, 0),
      now() + make_interval(months => coalesce(v_settings.points_expire_months, 12)),
      'استرجاع نقاط بعد إلغاء الطلب'
    );

    update public.profiles
    set loyalty_points = coalesce(loyalty_points, 0) + v_points
    where id = new.user_id;
  exception
    when unique_violation then
      null;
  end;

  return new;
end;
$$;

drop trigger if exists trg_loyalty_on_order_cancelled on public.orders;
create trigger trg_loyalty_on_order_cancelled
  after update of status on public.orders
  for each row
  execute function public.loyalty_on_order_cancelled();

-- ---------------------------------------------------------------------------
-- Checkout: apply redemption atomically when placing / updating an order
-- ---------------------------------------------------------------------------

create or replace function public.apply_order_loyalty_redeem(
  p_order_id uuid,
  p_points integer
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_order public.orders;
  v_settings public.loyalty_settings;
  v_balance integer;
  v_discount numeric;
  v_items_plus_fee numeric;
begin
  if auth.uid() is null then
    raise exception 'not_authenticated' using errcode = '42501';
  end if;
  if p_points is null or p_points <= 0 then
    raise exception 'invalid_points' using errcode = '22023';
  end if;

  select * into v_settings from public.loyalty_settings where id = 1;
  if p_points < v_settings.min_redeem_points then
    raise exception 'below_min_redeem' using errcode = 'P0001';
  end if;
  if (p_points % v_settings.points_per_egp_redeem) <> 0 then
    raise exception 'points_not_multiple' using errcode = '22023';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'order_not_found' using errcode = 'P0002';
  end if;
  if v_order.user_id is distinct from auth.uid()
     and not public.is_admin() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if coalesce(v_order.points_redeemed, 0) > 0 then
    raise exception 'already_redeemed' using errcode = 'P0001';
  end if;
  if v_order.status in ('cancelled', 'completed', 'delivered') then
    raise exception 'order_not_redeemable' using errcode = 'P0001';
  end if;

  select coalesce(loyalty_points, 0) into v_balance
  from public.profiles
  where id = v_order.user_id
  for update;
  if not found then
    raise exception 'customer_not_found' using errcode = 'P0002';
  end if;
  if v_balance < p_points then
    raise exception 'insufficient_points' using errcode = 'P0001';
  end if;

  v_discount := round(
    (p_points::numeric / v_settings.points_per_egp_redeem::numeric), 3
  );
  v_items_plus_fee := coalesce(v_order.total_amount, 0) + coalesce(v_order.points_discount, 0);
  if v_discount > (v_items_plus_fee - coalesce(v_order.delivery_fee, 0)) then
    -- Cap discount to items subtotal (never discount delivery).
    v_discount := greatest(0, v_items_plus_fee - coalesce(v_order.delivery_fee, 0));
    p_points := floor(v_discount * v_settings.points_per_egp_redeem)::integer;
    if p_points < v_settings.min_redeem_points then
      raise exception 'discount_exceeds_items' using errcode = 'P0001';
    end if;
  end if;

  update public.profiles
  set loyalty_points = v_balance - p_points
  where id = v_order.user_id;

  insert into public.loyalty_transactions (
    user_id, order_id, type, points, egp_value, note
  ) values (
    v_order.user_id, p_order_id, 'redeem', -p_points, v_discount,
    'خصم نقاط عند الطلب'
  );

  update public.orders
  set
    points_redeemed = p_points,
    points_discount = v_discount,
    total_amount = greatest(
      coalesce(v_order.delivery_fee, 0),
      coalesce(v_order.total_amount, 0) - v_discount
    )
  where id = p_order_id;

  return jsonb_build_object(
    'order_id', p_order_id,
    'points_redeemed', p_points,
    'points_discount', v_discount,
    'remaining_points', v_balance - p_points
  );
end;
$$;

revoke all on function public.apply_order_loyalty_redeem(uuid, integer)
  from public, anon;
grant execute on function public.apply_order_loyalty_redeem(uuid, integer)
  to authenticated;

-- ---------------------------------------------------------------------------
-- Cashier till redemption: switch 50→settings (default 100 pts = 1 EGP)
-- ---------------------------------------------------------------------------

create table if not exists public.loyalty_redemptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  cashier_id uuid references public.profiles (id) on delete set null,
  points_redeemed integer not null check (points_redeemed > 0),
  discount_amount numeric(10, 2) not null check (discount_amount > 0),
  created_at timestamptz not null default now()
);

create index if not exists loyalty_redemptions_user_created_idx
  on public.loyalty_redemptions (user_id, created_at desc);

alter table public.loyalty_redemptions enable row level security;

drop policy if exists "loyalty_redemptions_select" on public.loyalty_redemptions;
create policy "loyalty_redemptions_select" on public.loyalty_redemptions
  for select to authenticated
  using (
    user_id = (select auth.uid())
    or cashier_id = (select auth.uid())
    or public.is_admin()
  );

revoke insert, update, delete on public.loyalty_redemptions
  from anon, authenticated;
grant select on public.loyalty_redemptions to authenticated;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'loyalty_redemptions'
  ) then
    alter publication supabase_realtime add table public.loyalty_redemptions;
  end if;
end;
$$;

create or replace function public.is_cashier()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid() and role in ('cashier', 'admin')
  );
$$;

drop function if exists public.loyalty_customer(uuid);

create function public.loyalty_customer(p_user_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  customer public.profiles;
  v_settings public.loyalty_settings;
begin
  if not public.is_cashier() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  select * into customer from public.profiles where id = p_user_id;
  if not found then
    raise exception 'customer_not_found' using errcode = 'P0002';
  end if;
  select * into v_settings from public.loyalty_settings where id = 1;
  return jsonb_build_object(
    'user_id', customer.id,
    'full_name', customer.full_name,
    'phone', customer.phone,
    'loyalty_points', coalesce(customer.loyalty_points, 0),
    'points_per_egp_redeem', v_settings.points_per_egp_redeem,
    'min_redeem_points', v_settings.min_redeem_points
  );
end;
$$;

create or replace function public.redeem_loyalty_points(
  p_user_id uuid,
  p_discount_egp integer
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  points integer;
  to_deduct integer;
  redemption_id uuid;
  v_settings public.loyalty_settings;
begin
  if not public.is_cashier() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if p_discount_egp is null or p_discount_egp < 1 then
    raise exception 'invalid_discount' using errcode = '22023';
  end if;

  select * into v_settings from public.loyalty_settings where id = 1;
  to_deduct := p_discount_egp * v_settings.points_per_egp_redeem;
  if to_deduct < v_settings.min_redeem_points then
    raise exception 'below_min_redeem' using errcode = 'P0001';
  end if;

  select coalesce(loyalty_points, 0) into points
  from public.profiles
  where id = p_user_id
  for update;
  if not found then
    raise exception 'customer_not_found' using errcode = 'P0002';
  end if;
  if points < to_deduct then
    raise exception 'insufficient_points' using errcode = 'P0001';
  end if;

  update public.profiles
  set loyalty_points = points - to_deduct
  where id = p_user_id;

  insert into public.loyalty_redemptions
    (user_id, cashier_id, points_redeemed, discount_amount)
  values (p_user_id, auth.uid(), to_deduct, p_discount_egp)
  returning id into redemption_id;

  insert into public.loyalty_transactions (
    user_id, type, points, egp_value, note
  ) values (
    p_user_id, 'redeem', -to_deduct, p_discount_egp,
    'خصم نقاط من الكاشير'
  );

  return jsonb_build_object(
    'redemption_id', redemption_id,
    'points_redeemed', to_deduct,
    'discount_amount', p_discount_egp,
    'remaining_points', points - to_deduct
  );
end;
$$;

revoke execute on function public.loyalty_customer(uuid) from public, anon;
grant execute on function public.loyalty_customer(uuid) to authenticated;
revoke execute on function public.redeem_loyalty_points(uuid, integer)
  from public, anon;
grant execute on function public.redeem_loyalty_points(uuid, integer)
  to authenticated;

notify pgrst, 'reload schema';
