-- Standalone staff username/password login must get authenticated access to
-- orders without a prior email login. Safe additive / CREATE OR REPLACE only.

-- ---------- Device staff sessions (idempotent) ----------
create table if not exists public.device_staff_sessions (
  auth_user_id uuid primary key references auth.users (id) on delete cascade,
  staff_id uuid not null references public.staff (id) on delete cascade,
  staff_name text not null,
  staff_role text not null,
  staff_username text,
  profile_id uuid references public.profiles (id) on delete set null,
  updated_at timestamptz not null default now()
);

create index if not exists device_staff_sessions_staff_id_idx
  on public.device_staff_sessions (staff_id);

alter table public.device_staff_sessions enable row level security;

drop policy if exists device_staff_sessions_own on public.device_staff_sessions;
create policy device_staff_sessions_own
  on public.device_staff_sessions
  for all
  to authenticated
  using (auth_user_id = auth.uid())
  with check (auth_user_id = auth.uid());

create or replace function public.register_device_staff_session(p_staff_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  row public.staff%rowtype;
begin
  if auth.uid() is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  if p_staff_id is null then
    raise exception 'staff_required' using errcode = '22023';
  end if;

  select * into row from public.staff s where s.id = p_staff_id;
  if not found then
    raise exception 'staff_not_found' using errcode = '22023';
  end if;
  if not coalesce(row.is_active, true) then
    raise exception 'account_disabled' using errcode = '42501';
  end if;

  insert into public.device_staff_sessions as d (
    auth_user_id, staff_id, staff_name, staff_role, staff_username, profile_id, updated_at
  ) values (
    auth.uid(),
    row.id,
    coalesce(nullif(btrim(row.name), ''), row.username, 'staff'),
    public._staff_normalize_role(row.role),
    row.username,
    row.profile_id,
    now()
  )
  on conflict (auth_user_id) do update
  set
    staff_id = excluded.staff_id,
    staff_name = excluded.staff_name,
    staff_role = excluded.staff_role,
    staff_username = excluded.staff_username,
    profile_id = excluded.profile_id,
    updated_at = now();
end;
$$;

create or replace function public.clear_device_staff_session()
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    return;
  end if;
  delete from public.device_staff_sessions where auth_user_id = auth.uid();
end;
$$;

create or replace function public.has_active_staff_session()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.device_staff_sessions d
    where d.auth_user_id = (select auth.uid())
  );
$$;

-- Dashboard access: profile roles OR an active staff shift on this device.
create or replace function public.is_dashboard_staff()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.is_admin()
      or public.is_order_taker()
      or public.has_active_staff_session();
$$;

grant execute on function public.register_device_staff_session(uuid)
  to authenticated;
grant execute on function public.clear_device_staff_session()
  to authenticated;
grant execute on function public.has_active_staff_session()
  to authenticated;
grant execute on function public.is_dashboard_staff()
  to authenticated, anon;

-- ---------- RLS: orders / order_items allow active staff sessions ----------
drop policy if exists "orders_staff_select" on public.orders;
create policy "orders_staff_select" on public.orders
  for select to authenticated
  using (public.is_dashboard_staff());

drop policy if exists "orders_staff_insert" on public.orders;
create policy "orders_staff_insert" on public.orders
  for insert to authenticated
  with check (public.is_dashboard_staff());

drop policy if exists "orders_staff_update" on public.orders;
create policy "orders_staff_update" on public.orders
  for update to authenticated
  using (public.is_dashboard_staff())
  with check (public.is_dashboard_staff());

drop policy if exists "order_items_staff_select" on public.order_items;
create policy "order_items_staff_select" on public.order_items
  for select to authenticated
  using (
    public.is_dashboard_staff()
    or public.is_driver()
  );

drop policy if exists "order_items_prep_check_update" on public.order_items;
create policy "order_items_prep_check_update" on public.order_items
  for update to authenticated
  using (
    (public.is_dashboard_staff() or public.is_warehouse())
    and exists (
      select 1 from public.orders o
      where o.id = order_items.order_id
        and public.order_status_allows_live_edit(o.status)
        and o.prep_completed_at is null
    )
  )
  with check (
    (public.is_dashboard_staff() or public.is_warehouse())
    and exists (
      select 1 from public.orders o
      where o.id = order_items.order_id
        and public.order_status_allows_live_edit(o.status)
        and o.prep_completed_at is null
    )
  );

-- Live-edit eligibility for staff sessions (admin/taker roles on shift).
create or replace function public.can_live_edit_order(p_order_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  r public.orders%rowtype;
  shift_role text;
begin
  select * into r from public.orders where id = p_order_id;
  if not found then
    return false;
  end if;
  if not public.order_allows_live_edit(r) then
    return false;
  end if;
  if r.user_id = auth.uid() then
    return true;
  end if;
  if public.is_admin() or public.is_order_taker() then
    return true;
  end if;
  select d.staff_role into shift_role
  from public.device_staff_sessions d
  where d.auth_user_id = auth.uid()
  limit 1;
  return coalesce(shift_role, '') in ('admin', 'taker');
end;
$$;

grant execute on function public.can_live_edit_order(uuid) to authenticated;

-- Table privileges for authenticated staff dashboard.
grant select, insert, update on table public.orders to authenticated;
grant select, insert, update, delete on table public.order_items to authenticated;
grant select on table public.products to authenticated;

-- ---------- Recompute order total from saved items (edit order) ----------
create or replace function public.apply_order_edit(
  p_order_id uuid,
  p_items jsonb,
  p_payment_method text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  r public.orders%rowtype;
  item jsonb;
  pid uuid;
  qty int;
  price numeric;
  grams int;
  item_notes text;
  items_total numeric := 0;
  fee numeric := 0;
  discount numeric := 0;
  line_count int := 0;
begin
  if auth.uid() is null then
    raise exception 'Not signed in' using errcode = '28000';
  end if;

  select * into r from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;
  if not public.can_live_edit_order(p_order_id) then
    raise exception 'لا يمكن تعديل هذا الطلب الآن' using errcode = 'P0001';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) < 1 then
    raise exception 'يجب أن يحتوي الطلب على صنف واحد على الأقل'
      using errcode = 'P0001';
  end if;

  delete from public.order_items where order_id = p_order_id;

  for item in select * from jsonb_array_elements(p_items)
  loop
    pid := nullif(item ->> 'product_id', '')::uuid;
    if pid is null then
      raise exception 'product_id مطلوب' using errcode = 'P0001';
    end if;
    qty := greatest(1, coalesce((item ->> 'quantity')::int, 1));
    price := coalesce((item ->> 'price_at_time')::numeric, 0);
    grams := null;
    if item ? 'weight_in_grams'
       and nullif(item ->> 'weight_in_grams', '') is not null then
      grams := (item ->> 'weight_in_grams')::int;
    end if;

    item_notes := nullif(btrim(coalesce(item ->> 'notes', '')), '');

    insert into public.order_items (
      order_id, product_id, quantity, price_at_time, weight_in_grams, notes
    ) values (p_order_id, pid, qty, price, grams, item_notes);

    line_count := line_count + 1;
  end loop;

  -- Always recompute from the final persisted rows (source of truth).
  select coalesce(sum(
    case
      when oi.weight_in_grams is not null and oi.weight_in_grams > 0
        then round(oi.price_at_time * oi.weight_in_grams / 1000.0, 2)
      else oi.price_at_time * oi.quantity
    end
  ), 0)
  into items_total
  from public.order_items oi
  where oi.order_id = p_order_id;

  fee := coalesce(r.delivery_fee, 0);
  discount := coalesce(r.points_discount, 0);

  update public.orders
  set total_amount = greatest(0, items_total + fee - discount),
      is_being_edited = false,
      editing_started_by = null,
      items_updated_at = timezone('utc', now())
  where id = p_order_id;

  if nullif(btrim(coalesce(p_payment_method, '')), '') is not null then
    perform public.apply_order_payment_change(p_order_id, p_payment_method);
  end if;

  return jsonb_build_object(
    'order_id', p_order_id,
    'item_count', line_count,
    'items_total', items_total,
    'delivery_fee', fee,
    'discount', discount,
    'total_amount', greatest(0, items_total + fee - discount),
    'items_updated_at', timezone('utc', now()),
    'payment_method',
      (select o.payment_method from public.orders o where o.id = p_order_id)
  );
end;
$$;

revoke all on function public.apply_order_edit(uuid, jsonb, text)
  from public, anon;
grant execute on function public.apply_order_edit(uuid, jsonb, text)
  to authenticated;

notify pgrst, 'reload schema';
