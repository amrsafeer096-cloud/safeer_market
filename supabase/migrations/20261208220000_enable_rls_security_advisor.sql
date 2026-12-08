-- Fix Supabase Security Advisor: "Policy Exists RLS Disabled" /
-- "Table publicly accessible" on public tables that already had (or should
-- have) policies while rowsecurity stayed false.
--
-- Access model (unchanged for apps):
--   * Flutter Customer + Admin use the anon key + user JWT (authenticated).
--   * sync_orders_to_fujitsu.py / sync_direct.py use the service_role key,
--     which bypasses RLS — enabling RLS here does not block them.
--   * Phone-order / loyalty / staff writes that go through SECURITY DEFINER
--     RPCs also bypass RLS.
--
-- Safe to re-run.

-- ---------------------------------------------------------------------------
-- 0. Helper roles used by policies (is_driver was missing in production)
-- ---------------------------------------------------------------------------

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.profiles
    where id = (select auth.uid())
      and role = 'admin'
      and coalesce(staff_disabled, false) = false
  );
$$;

create or replace function public.is_warehouse()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.profiles
    where id = (select auth.uid())
      and role = 'warehouse'
      and coalesce(staff_disabled, false) = false
  );
$$;

create or replace function public.is_order_taker()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.profiles
    where id = (select auth.uid())
      and role in ('admin', 'warehouse', 'cashier')
      and coalesce(staff_disabled, false) = false
  );
$$;

create or replace function public.is_driver()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.profiles
    where id = (select auth.uid())
      and role = 'driver'
      and coalesce(staff_disabled, false) = false
  );
$$;

grant execute on function public.is_admin() to authenticated;
grant execute on function public.is_warehouse() to authenticated;
grant execute on function public.is_order_taker() to authenticated;
grant execute on function public.is_driver() to authenticated;

-- ---------------------------------------------------------------------------
-- 1. addresses — own rows + admin; drop legacy duplicates
-- ---------------------------------------------------------------------------

alter table public.addresses enable row level security;
alter table public.addresses alter column user_id set default auth.uid();

drop policy if exists "Allow authenticated users to insert their own addresses"
  on public.addresses;
drop policy if exists "Allow authenticated users to select their own addresses"
  on public.addresses;
drop policy if exists "Enable insert for users based on user_id"
  on public.addresses;
drop policy if exists "addresses_select_own" on public.addresses;
drop policy if exists "addresses_insert_own" on public.addresses;
drop policy if exists "addresses_update_own" on public.addresses;
drop policy if exists "addresses_delete_own" on public.addresses;
drop policy if exists "addresses_admin_all" on public.addresses;
drop policy if exists "addresses_staff_all" on public.addresses;

create policy "addresses_select_own" on public.addresses
  for select to authenticated
  using ((select auth.uid()) = user_id);

create policy "addresses_insert_own" on public.addresses
  for insert to authenticated
  with check ((select auth.uid()) = user_id);

create policy "addresses_update_own" on public.addresses
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create policy "addresses_delete_own" on public.addresses
  for delete to authenticated
  using ((select auth.uid()) = user_id);

create policy "addresses_staff_all" on public.addresses
  for all to authenticated
  using (public.is_admin() or public.is_order_taker())
  with check (public.is_admin() or public.is_order_taker());

revoke all on table public.addresses from anon;

-- ---------------------------------------------------------------------------
-- 2. favorites — customer own rows only
-- ---------------------------------------------------------------------------

alter table public.favorites enable row level security;

drop policy if exists "favorites_select_own" on public.favorites;
drop policy if exists "favorites_insert_own" on public.favorites;
drop policy if exists "favorites_delete_own" on public.favorites;

create policy "favorites_select_own" on public.favorites
  for select to authenticated
  using ((select auth.uid()) = user_id);

create policy "favorites_insert_own" on public.favorites
  for insert to authenticated
  with check ((select auth.uid()) = user_id);

create policy "favorites_delete_own" on public.favorites
  for delete to authenticated
  using ((select auth.uid()) = user_id);

revoke all on table public.favorites from anon;

-- ---------------------------------------------------------------------------
-- 3. profiles — own row + staff read customers; role changes guarded by trigger
-- ---------------------------------------------------------------------------

alter table public.profiles enable row level security;

drop policy if exists "profiles_select_own" on public.profiles;
drop policy if exists "profiles_insert_own" on public.profiles;
drop policy if exists "profiles_update_own" on public.profiles;
drop policy if exists "profiles_staff_select" on public.profiles;
drop policy if exists "profiles_warehouse_select_customers" on public.profiles;
drop policy if exists "profiles_driver_select_customers" on public.profiles;
drop policy if exists "profiles_admin_all" on public.profiles;

create policy "profiles_select_own" on public.profiles
  for select to authenticated
  using ((select auth.uid()) = id);

create policy "profiles_insert_own" on public.profiles
  for insert to authenticated
  with check ((select auth.uid()) = id);

create policy "profiles_update_own" on public.profiles
  for update to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id);

-- Admin dashboard / warehouse / cashiers / drivers need customer names.
create policy "profiles_staff_select" on public.profiles
  for select to authenticated
  using (
    public.is_admin()
    or public.is_order_taker()
    or public.is_driver()
  );

create policy "profiles_admin_update" on public.profiles
  for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());

revoke all on table public.profiles from anon;

-- ---------------------------------------------------------------------------
-- 4. staff — authenticated read; writes stay on SECURITY DEFINER RPCs
-- ---------------------------------------------------------------------------

alter table public.staff enable row level security;

drop policy if exists "staff_select_authenticated" on public.staff;
drop policy if exists "staff_admin_all" on public.staff;

create policy "staff_select_authenticated" on public.staff
  for select to authenticated
  using (true);

create policy "staff_admin_write" on public.staff
  for all to authenticated
  using (public.is_admin() or public.has_permission('manage_preparers')
         or public.has_permission('manage_drivers'))
  with check (public.is_admin() or public.has_permission('manage_preparers')
              or public.has_permission('manage_drivers'));

revoke all on table public.staff from anon;

-- ---------------------------------------------------------------------------
-- 5. products — public catalog read; admin write
-- ---------------------------------------------------------------------------

alter table public.products enable row level security;

drop policy if exists "Products are public" on public.products;
drop policy if exists "products_public_select" on public.products;
drop policy if exists "products_admin_update" on public.products;
drop policy if exists "products_admin_insert" on public.products;
drop policy if exists "products_admin_delete" on public.products;

create policy "products_public_select" on public.products
  for select to anon, authenticated
  using (true);

create policy "products_admin_insert" on public.products
  for insert to authenticated
  with check (public.is_admin());

create policy "products_admin_update" on public.products
  for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());

create policy "products_admin_delete" on public.products
  for delete to authenticated
  using (public.is_admin());

revoke insert, update, delete, truncate, references, trigger
  on table public.products from anon;
grant select on table public.products to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. orders — customers own + staff operate; phone orders via DEFINER RPCs
-- ---------------------------------------------------------------------------

alter table public.orders enable row level security;

drop policy if exists "orders_customer_select" on public.orders;
drop policy if exists "orders_customer_insert" on public.orders;
drop policy if exists "orders_customer_cancel" on public.orders;
drop policy if exists "orders_staff_select" on public.orders;
drop policy if exists "orders_staff_update" on public.orders;
drop policy if exists "orders_staff_insert" on public.orders;
drop policy if exists "orders_warehouse_select" on public.orders;
drop policy if exists "orders_warehouse_advance" on public.orders;
drop policy if exists "orders_driver_select" on public.orders;
drop policy if exists "orders_driver_accept" on public.orders;
drop policy if exists "orders_driver_deliver" on public.orders;
drop policy if exists "orders_live_edit_flags" on public.orders;
drop policy if exists "orders_admin_all" on public.orders;

create policy "orders_customer_select" on public.orders
  for select to authenticated
  using (user_id = (select auth.uid()));

create policy "orders_customer_insert" on public.orders
  for insert to authenticated
  with check (user_id = (select auth.uid()));

create policy "orders_customer_cancel" on public.orders
  for update to authenticated
  using (
    user_id = (select auth.uid())
    and status in ('pending', 'new', 'preparing')
  )
  with check (
    user_id = (select auth.uid())
    and status = 'cancelled'
    and cancellation_reason is not null
    and length(btrim(cancellation_reason)) between 1 and 200
  );

-- Admin dashboard / reception / preparers (warehouse+cashier via is_order_taker).
create policy "orders_staff_select" on public.orders
  for select to authenticated
  using (public.is_admin() or public.is_order_taker());

create policy "orders_staff_insert" on public.orders
  for insert to authenticated
  with check (public.is_admin() or public.is_order_taker());

create policy "orders_staff_update" on public.orders
  for update to authenticated
  using (public.is_admin() or public.is_order_taker())
  with check (public.is_admin() or public.is_order_taker());

-- Drivers: unassigned ready orders + their own assigned deliveries.
create policy "orders_driver_select" on public.orders
  for select to authenticated
  using (
    public.is_driver()
    and (
      (status = 'ready_for_delivery' and driver_id is null)
      or driver_id = (select auth.uid())
    )
  );

create policy "orders_driver_accept" on public.orders
  for update to authenticated
  using (
    public.is_driver()
    and status = 'ready_for_delivery'
    and driver_id is null
  )
  with check (
    driver_id = (select auth.uid())
    and status = 'out_for_delivery'
  );

create policy "orders_driver_deliver" on public.orders
  for update to authenticated
  using (
    public.is_driver()
    and driver_id = (select auth.uid())
    and status in ('out_for_delivery', 'ready_for_delivery')
  )
  with check (
    driver_id = (select auth.uid())
    and status in ('out_for_delivery', 'delivered')
  );

-- Keep the live-edit flag policy for owner / taker edits while an order is open.
create policy "orders_live_edit_flags" on public.orders
  for update to authenticated
  using (
    public.order_allows_live_edit(orders)
    and (
      user_id = (select auth.uid())
      or public.is_admin()
      or public.is_order_taker()
    )
  )
  with check (
    public.order_status_allows_live_edit(status)
    and (
      user_id = (select auth.uid())
      or public.is_admin()
      or public.is_order_taker()
    )
  );

revoke all on table public.orders from anon;

-- ---------------------------------------------------------------------------
-- 7. order_items — customer checkout + staff ops (existing live-edit kept)
-- ---------------------------------------------------------------------------

alter table public.order_items enable row level security;

drop policy if exists "order_items_customer_select" on public.order_items;
drop policy if exists "order_items_customer_insert" on public.order_items;
drop policy if exists "order_items_staff_select" on public.order_items;
drop policy if exists "order_items_warehouse_select" on public.order_items;
drop policy if exists "order_items_live_edit_insert" on public.order_items;
drop policy if exists "order_items_live_edit_update" on public.order_items;
drop policy if exists "order_items_live_edit_delete" on public.order_items;
drop policy if exists "order_items_prep_check_update" on public.order_items;

create policy "order_items_customer_select" on public.order_items
  for select to authenticated
  using (
    exists (
      select 1 from public.orders o
      where o.id = order_items.order_id
        and o.user_id = (select auth.uid())
    )
  );

create policy "order_items_customer_insert" on public.order_items
  for insert to authenticated
  with check (
    exists (
      select 1 from public.orders o
      where o.id = order_id
        and o.user_id = (select auth.uid())
    )
  );

create policy "order_items_staff_select" on public.order_items
  for select to authenticated
  using (
    public.is_admin()
    or public.is_order_taker()
    or public.is_driver()
  );

create policy "order_items_live_edit_insert" on public.order_items
  for insert to authenticated
  with check (public.can_live_edit_order(order_id));

create policy "order_items_live_edit_update" on public.order_items
  for update to authenticated
  using (public.can_live_edit_order(order_id))
  with check (public.can_live_edit_order(order_id));

create policy "order_items_live_edit_delete" on public.order_items
  for delete to authenticated
  using (public.can_live_edit_order(order_id));

create policy "order_items_prep_check_update" on public.order_items
  for update to authenticated
  using (
    (public.is_admin() or public.is_warehouse() or public.is_order_taker())
    and exists (
      select 1 from public.orders o
      where o.id = order_items.order_id
        and public.order_status_allows_live_edit(o.status)
        and o.prep_completed_at is null
    )
  )
  with check (
    (public.is_admin() or public.is_warehouse() or public.is_order_taker())
    and exists (
      select 1 from public.orders o
      where o.id = order_items.order_id
        and public.order_status_allows_live_edit(o.status)
        and o.prep_completed_at is null
    )
  );

revoke all on table public.order_items from anon;

-- ---------------------------------------------------------------------------
-- 8. loyalty award ledgers — own/admin select (writes via DEFINER RPCs)
-- ---------------------------------------------------------------------------

alter table public.loyalty_campaign_awards enable row level security;
alter table public.loyalty_order_awards enable row level security;
alter table public.loyalty_weekly_awards enable row level security;

drop policy if exists "loyalty_awards_own_select" on public.loyalty_campaign_awards;
drop policy if exists "loyalty_order_awards_own_select" on public.loyalty_order_awards;
drop policy if exists "loyalty_weekly_own_select" on public.loyalty_weekly_awards;

create policy "loyalty_awards_own_select" on public.loyalty_campaign_awards
  for select to authenticated
  using (user_id = (select auth.uid()) or public.is_admin());

create policy "loyalty_order_awards_own_select" on public.loyalty_order_awards
  for select to authenticated
  using (user_id = (select auth.uid()) or public.is_admin());

create policy "loyalty_weekly_own_select" on public.loyalty_weekly_awards
  for select to authenticated
  using (user_id = (select auth.uid()) or public.is_admin());

revoke all on table public.loyalty_campaign_awards from anon;
revoke all on table public.loyalty_order_awards from anon;
revoke all on table public.loyalty_weekly_awards from anon;

-- ---------------------------------------------------------------------------
-- 9. app_receipts / app_receipt_items / app_suppliers — warehouse drafts
--    (status uses Arabic «مبدئي» as the mobile app sends)
-- ---------------------------------------------------------------------------

alter table public.app_receipts enable row level security;
alter table public.app_receipt_items enable row level security;
alter table public.app_suppliers enable row level security;

drop policy if exists "app_receipts_warehouse_select" on public.app_receipts;
drop policy if exists "app_receipts_warehouse_insert" on public.app_receipts;
drop policy if exists "app_receipts_warehouse_delete" on public.app_receipts;
drop policy if exists "app_receipts_admin_select" on public.app_receipts;

create policy "app_receipts_warehouse_select" on public.app_receipts
  for select to authenticated
  using (public.is_warehouse() or public.is_admin());

create policy "app_receipts_warehouse_insert" on public.app_receipts
  for insert to authenticated
  with check (public.is_warehouse() and status = 'مبدئي');

create policy "app_receipts_warehouse_delete" on public.app_receipts
  for delete to authenticated
  using (public.is_warehouse() and status = 'مبدئي');

drop policy if exists "app_receipt_items_warehouse_select" on public.app_receipt_items;
drop policy if exists "app_receipt_items_warehouse_insert" on public.app_receipt_items;

create policy "app_receipt_items_warehouse_select" on public.app_receipt_items
  for select to authenticated
  using (
    (public.is_warehouse() or public.is_admin())
    and exists (
      select 1 from public.app_receipts r
      where r.id = app_receipt_items.receipt_id
    )
  );

create policy "app_receipt_items_warehouse_insert" on public.app_receipt_items
  for insert to authenticated
  with check (
    public.is_warehouse()
    and exists (
      select 1 from public.app_receipts r
      where r.id = receipt_id
        and r.status = 'مبدئي'
    )
  );

drop policy if exists "app_suppliers_warehouse_select" on public.app_suppliers;

create policy "app_suppliers_warehouse_select" on public.app_suppliers
  for select to authenticated
  using (public.is_warehouse() or public.is_admin());

revoke all on table public.app_receipts from anon;
revoke all on table public.app_receipt_items from anon;
revoke all on table public.app_suppliers from anon;

-- ---------------------------------------------------------------------------
-- 10. Harden mutable search_path on common helpers / triggers (safe)
-- ---------------------------------------------------------------------------

do $$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in (
        'protect_profile_role',
        'protect_subscription_columns',
        'guard_driver_order_update',
        'guard_customer_order_cancel',
        'order_allows_live_edit',
        'order_status_allows_live_edit',
        'calculate_allowed_prep_minutes',
        'compute_prep_score_pct',
        'compose_fujitsu_address',
        'all_admin_permissions',
        'auto_mark_messages_read_on_chat_reset',
        'handle_new_support_message',
        'mark_support_messages_delivered',
        'mark_support_messages_read',
        'sync_support_messages_columns',
        '_staff_hash_password',
        '_staff_normalize_role',
        '_staff_password_matches',
        '_staff_valid_phone'
      )
  loop
    execute format('alter function %s set search_path = public', r.sig);
  end loop;
end;
$$;

-- redeem_loyalty_points keeps explicit schema refs; pin search_path too.
do $$
begin
  if to_regprocedure('public.redeem_loyalty_points(integer, uuid)') is not null then
    alter function public.redeem_loyalty_points(integer, uuid) set search_path = public;
  end if;
end;
$$;

notify pgrst, 'reload schema';
