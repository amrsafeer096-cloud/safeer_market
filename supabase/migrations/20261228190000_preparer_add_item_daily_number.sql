-- Additive preparer grants, stable order-edit lines, and daily order numbers.
-- No DROP / DELETE / TRUNCATE of business data. orders.id stays the primary key.

alter table public.orders
  add column if not exists daily_order_number integer;

alter table public.orders
  add column if not exists items_updated_by text;

alter table public.order_items
  add column if not exists added_by text;

comment on column public.orders.daily_order_number is
  'Sequential number for the Africa/Cairo calendar day. Resets at 00:00 Cairo. Not a primary key.';

create index if not exists orders_daily_number_idx
  on public.orders (created_at, daily_order_number);

create or replace function public.cairo_order_day(p_at timestamptz)
returns date
language sql
immutable
as $$
  select (p_at at time zone 'Africa/Cairo')::date;
$$;

create or replace function public.assign_daily_order_number()
returns trigger
language plpgsql
as $$
declare
  cairo_day date;
begin
  if new.daily_order_number is not null and new.daily_order_number > 0 then
    return new;
  end if;
  cairo_day := public.cairo_order_day(coalesce(new.created_at, now()));
  perform pg_advisory_xact_lock(hashtext('daily_order:' || cairo_day::text));
  select coalesce(max(o.daily_order_number), 0) + 1
    into new.daily_order_number
  from public.orders o
  where public.cairo_order_day(o.created_at) = cairo_day;
  return new;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_trigger
    where tgname = 'trg_assign_daily_order_number'
  ) then
    create trigger trg_assign_daily_order_number
      before insert on public.orders
      for each row
      execute function public.assign_daily_order_number();
  end if;
end;
$$;

-- Deterministic backfill for rows that still have no daily number.
update public.orders o
set daily_order_number = ranked.n
from (
  select
    id,
    row_number() over (
      partition by public.cairo_order_day(created_at)
      order by created_at asc, id asc
    ) as n
  from public.orders
) ranked
where o.id = ranked.id
  and o.daily_order_number is null;

-- ---------- Permission catalog ----------
create or replace function public.staff_permission_catalog()
returns text[]
language sql
immutable
as $$
  select array[
    'can_receive_orders',
    'can_edit_orders',
    'can_cancel_orders',
    'can_set_delivery_fee',
    'can_view_order_status',
    'can_search_orders',
    'can_change_preparer',
    'can_hold_order',
    'can_send_substitutes',
    'can_add_order_items',
    'can_manage_products',
    'can_manage_promotions',
    'can_approve_promotions',
    'can_manage_magazines',
    'can_manage_support',
    'can_send_notifications',
    'can_view_reports',
    'can_export_reports',
    'can_access_system_admin',
    'can_manage_staff_permissions',
    'receive_orders',
    'order_status',
    'search_orders',
    'view_reports',
    'export_reports',
    'manage_system',
    'manage_products',
    'manage_magazines',
    'manage_support',
    'send_notifications',
    'approve_subscriptions',
    'manage_customers',
    'delete_customers',
    'manage_preparers',
    'manage_drivers',
    'manage_users',
    'manage_zones',
    'start_prep',
    'finish_prep',
    'assign_driver',
    'cancel_order',
    'send_alternatives',
    'edit_orders',
    'can_switch_order'
  ]::text[];
$$;

-- Keep existing lines (and their is_prepared flags) when the receiver edits.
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
  existing_id uuid;
  kept uuid[] := '{}';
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
    existing_id := nullif(item ->> 'id', '')::uuid;

    if existing_id is not null and exists (
      select 1 from public.order_items
      where id = existing_id and order_id = p_order_id
    ) then
      update public.order_items
      set product_id = pid,
          quantity = qty,
          price_at_time = price,
          weight_in_grams = grams,
          notes = item_notes
      where id = existing_id;
      kept := array_append(kept, existing_id);
    else
      insert into public.order_items (
        order_id, product_id, quantity, price_at_time, weight_in_grams, notes, is_prepared
      ) values (p_order_id, pid, qty, price, grams, item_notes, false)
      returning id into existing_id;
      kept := array_append(kept, existing_id);
    end if;
    line_count := line_count + 1;
  end loop;

  -- Remove only lines the receiver dropped. Surviving ids keep is_prepared.
  delete from public.order_items
  where order_id = p_order_id
    and not (id = any (kept));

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
      items_updated_at = timezone('utc', now()),
      items_updated_by = coalesce(
        (select d.staff_name from public.device_staff_sessions d
          where d.auth_user_id = auth.uid() limit 1),
        items_updated_by
      )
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

create or replace function public.staff_shift_allows(p_key text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  shift_staff uuid;
  shift_role text;
  keys text[];
begin
  if auth.uid() is null then
    return false;
  end if;
  select d.staff_id, public._staff_normalize_role(d.staff_role)
    into shift_staff, shift_role
  from public.device_staff_sessions d
  where d.auth_user_id = auth.uid()
  limit 1;
  if shift_role = 'admin' then
    return true;
  end if;
  if shift_staff is null then
    return public.is_admin();
  end if;
  if shift_staff is null then
    return public.is_admin();
  end if;
  keys := public.staff_member_permissions(shift_staff);
  return p_key = any (keys);
end;
$$;

create or replace function public.add_order_item(
  p_order_id uuid,
  p_product_id uuid,
  p_quantity integer default 1,
  p_weight_in_grams integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  r public.orders%rowtype;
  p public.products%rowtype;
  unit_price numeric;
  line_price numeric;
  qty integer;
  grams integer;
  new_id uuid;
  items_total numeric := 0;
begin
  if auth.uid() is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  if not (
    public.is_admin()
    or public.staff_shift_allows('can_add_order_items')
    or public.staff_shift_allows('can_edit_orders')
  ) then
    raise exception 'لا تملك صلاحية إضافة صنف للطلب' using errcode = '42501';
  end if;

  select * into r from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'الطلب غير موجود' using errcode = 'P0002';
  end if;
  if r.status in ('cancelled', 'delivered') or r.prep_completed_at is not null then
    raise exception 'لا يمكن إضافة صنف لهذا الطلب الآن' using errcode = 'P0001';
  end if;

  select * into p from public.products where id = p_product_id;
  if not found then
    raise exception 'الصنف غير موجود' using errcode = 'P0002';
  end if;

  unit_price := case
    when p.discount_price is not null and p.discount_price > 0 and p.discount_price < p.price
      then p.discount_price
    else p.price
  end;
  grams := case when p_weight_in_grams is not null and p_weight_in_grams > 0
    then p_weight_in_grams else null end;
  qty := case when grams is not null then 1 else greatest(1, coalesce(p_quantity, 1)) end;
  -- Same convention as place_phone_order: price_at_time is the charged line price.
  line_price := case
    when grams is not null then round(unit_price * grams / 1000.0, 2)
    else unit_price
  end;

  insert into public.order_items (
    order_id, product_id, quantity, price_at_time, weight_in_grams, is_prepared, added_by
  ) values (
    p_order_id, p_product_id, qty, line_price, grams, false,
    (select d.staff_name from public.device_staff_sessions d
      where d.auth_user_id = auth.uid() limit 1)
  ) returning id into new_id;

  select coalesce(sum(oi.price_at_time * oi.quantity), 0)
  into items_total
  from public.order_items oi
  where oi.order_id = p_order_id;

  update public.orders
  set total_amount = greatest(0, items_total + coalesce(delivery_fee, 0) - coalesce(points_discount, 0)),
      items_updated_at = timezone('utc', now()),
      items_updated_by = coalesce(
        (select d.staff_name from public.device_staff_sessions d
          where d.auth_user_id = auth.uid() limit 1),
        items_updated_by
      )
  where id = p_order_id;

  return jsonb_build_object(
    'id', new_id,
    'order_id', p_order_id,
    'total_amount', (select total_amount from public.orders where id = p_order_id)
  );
end;
$$;

revoke all on function public.add_order_item(uuid, uuid, integer, integer) from public, anon;
grant execute on function public.add_order_item(uuid, uuid, integer, integer) to authenticated;
grant execute on function public.staff_shift_allows(text) to authenticated;

notify pgrst, 'reload schema';
