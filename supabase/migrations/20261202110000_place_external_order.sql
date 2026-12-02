-- External cashier orders («أوردر خارجي»): walk-in purchases that need a
-- driver, with no order_items and no Fujitsu sync (fujitsu_order_id=SKIPPED).

-- ---------------------------------------------------------------------------
-- 1) place_external_order — create without items
-- ---------------------------------------------------------------------------
create or replace function public.place_external_order(
  p_customer_name text,
  p_customer_phone text,
  p_address text,
  p_invoice_total numeric default 0,
  p_delivery_fee numeric default 0,
  p_paid_in_store boolean default false,
  p_payment_method text default 'cash',
  p_driver_name text default null,
  p_admin_note text default null,
  p_pos_receipt_number text default null,
  p_pos_customer_id bigint default null,
  p_user_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_order_id uuid;
  taker text;
  method text := lower(btrim(coalesce(p_payment_method, 'cash')));
  paid_store boolean := coalesce(p_paid_in_store, false);
  fee numeric := coalesce(p_delivery_fee, 0);
  invoice numeric := coalesce(p_invoice_total, 0);
  collectable numeric;
  pay_status text;
  order_status text;
  driver text := nullif(btrim(coalesce(p_driver_name, '')), '');
  note text := nullif(btrim(coalesce(p_admin_note, '')), '');
  receipt_no text := nullif(btrim(coalesce(p_pos_receipt_number, '')), '');
  cust_name text := nullif(btrim(coalesce(p_customer_name, '')), '');
  cust_phone text := nullif(btrim(coalesce(p_customer_phone, '')), '');
  cust_address text := nullif(btrim(coalesce(p_address, '')), '');
begin
  if not public.is_order_taker() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;

  if cust_name is null then
    raise exception 'customer_name_required' using errcode = '22023';
  end if;
  if cust_phone is null then
    raise exception 'customer_phone_required' using errcode = '22023';
  end if;
  if fee < 0 or fee > 500 then
    raise exception 'invalid_delivery_fee' using errcode = '22023';
  end if;
  if invoice < 0 then
    raise exception 'invalid_invoice_total' using errcode = '22023';
  end if;

  -- Normalize payment: paid-in-store checkbox wins.
  if paid_store then
    method := 'paid_in_store';
  end if;
  if method not in ('cash', 'visa_on_delivery', 'paid_in_store', 'visa', 'card') then
    raise exception 'invalid_payment_method' using errcode = '22023';
  end if;
  if method in ('visa', 'card') then
    method := 'visa_on_delivery';
  end if;

  pay_status := case
    when method = 'paid_in_store' or paid_store then 'paid'
    else 'unpaid'
  end;

  -- Amount the driver should collect: 0 when fully paid in store.
  collectable := case
    when paid_store or method = 'paid_in_store' then 0
    else invoice + fee
  end;

  if driver is not null then
    order_status := 'out_for_delivery';
  else
    order_status := 'ready_for_delivery';
  end if;

  select full_name into taker from public.profiles where id = auth.uid();

  insert into public.orders (
    user_id,
    pos_customer_id,
    customer_name,
    customer_phone,
    address_details,
    delivery_fee,
    total_amount,
    status,
    payment_method,
    payment_status,
    order_source,
    taker_name,
    driver_name,
    admin_note,
    pos_receipt_number,
    fujitsu_order_id
  ) values (
    p_user_id,
    p_pos_customer_id,
    cust_name,
    cust_phone,
    cust_address,
    fee,
    collectable,
    order_status,
    method,
    pay_status,
    'external',
    taker,
    driver,
    note,
    receipt_no,
    'SKIPPED'
  )
  returning id into new_order_id;

  if p_pos_customer_id is not null then
    update public.pos_customers
    set last_seen = now()::timestamp
    where id = p_pos_customer_id;
  end if;

  return new_order_id;
end;
$$;

revoke all on function public.place_external_order(
  text, text, text, numeric, numeric, boolean, text, text, text, text, bigint, uuid
) from public, anon;
grant execute on function public.place_external_order(
  text, text, text, numeric, numeric, boolean, text, text, text, text, bigint, uuid
) to authenticated;

-- ---------------------------------------------------------------------------
-- 2) Never enqueue Fujitsu sync for external / SKIPPED orders
-- ---------------------------------------------------------------------------
create or replace function public.enqueue_fujitsu_sync(
  p_order_id uuid,
  p_action text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  src text;
  fj text;
begin
  if p_order_id is null or p_action is null or btrim(p_action) = '' then
    return;
  end if;

  select lower(coalesce(order_source, '')), coalesce(fujitsu_order_id, '')
    into src, fj
  from public.orders
  where id = p_order_id;

  if not found then
    return;
  end if;

  if src = 'external' or upper(btrim(fj)) = 'SKIPPED' then
    return;
  end if;

  if exists (
    select 1
    from public.fujitsu_sync_queue q
    where q.order_id = p_order_id
      and q.action = p_action
      and q.status = 'pending'
  ) then
    return;
  end if;

  insert into public.fujitsu_sync_queue (order_id, action)
  values (p_order_id, p_action);
exception
  when others then
    raise warning 'enqueue_fujitsu_sync(%) failed: %', p_action, sqlerrm;
end;
$$;

create or replace function public.trg_orders_fujitsu_queue_insert()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if coalesce(new.updated_by_fujitsu, false) then
    return new;
  end if;
  if lower(coalesce(new.order_source, '')) = 'external'
     or upper(btrim(coalesce(new.fujitsu_order_id, ''))) = 'SKIPPED' then
    return new;
  end if;
  perform public.enqueue_fujitsu_sync(new.id, 'create');
  return new;
end;
$$;

create or replace function public.trg_orders_fujitsu_queue_update()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  only_bridge boolean;
begin
  if coalesce(new.updated_by_fujitsu, false) then
    new.updated_by_fujitsu := false;
    return new;
  end if;

  if lower(coalesce(new.order_source, '')) = 'external'
     or upper(btrim(coalesce(new.fujitsu_order_id, ''))) = 'SKIPPED'
     or upper(btrim(coalesce(old.fujitsu_order_id, ''))) = 'SKIPPED' then
    return new;
  end if;

  only_bridge :=
       new.status is not distinct from old.status
   and new.preparer_name is not distinct from old.preparer_name
   and new.driver_name is not distinct from old.driver_name
   and new.customer_name is not distinct from old.customer_name
   and new.customer_phone is not distinct from old.customer_phone
   and new.address_details is not distinct from old.address_details
   and new.delivery_fee is not distinct from old.delivery_fee
   and new.payment_method is not distinct from old.payment_method
   and new.total_amount is not distinct from old.total_amount
   and new.is_being_edited is not distinct from old.is_being_edited
   and new.items_updated_at is not distinct from old.items_updated_at
   and new.cancellation_reason is not distinct from old.cancellation_reason
   and new.pos_customer_id is not distinct from old.pos_customer_id
   and new.fujitsu_zone_id is not distinct from old.fujitsu_zone_id
   and new.fujitsu_address_id is not distinct from old.fujitsu_address_id;

  if only_bridge then
    return new;
  end if;

  if new.status is distinct from old.status
     and lower(coalesce(new.status, '')) in ('cancelled', 'canceled') then
    perform public.enqueue_fujitsu_sync(new.id, 'cancel');
    return new;
  end if;

  if new.items_updated_at is distinct from old.items_updated_at
     and coalesce(new.is_being_edited, false) = false then
    perform public.enqueue_fujitsu_sync(new.id, 'update_items');
  end if;

  if new.address_details is distinct from old.address_details
     or new.delivery_fee is distinct from old.delivery_fee
     or new.payment_method is distinct from old.payment_method
     or new.customer_name is distinct from old.customer_name
     or new.customer_phone is distinct from old.customer_phone
     or new.fujitsu_address_id is distinct from old.fujitsu_address_id
     or new.fujitsu_zone_id is distinct from old.fujitsu_zone_id then
    perform public.enqueue_fujitsu_sync(new.id, 'update_header');
  end if;

  if new.preparer_name is distinct from old.preparer_name
     and nullif(btrim(coalesce(new.preparer_name, '')), '') is not null then
    perform public.enqueue_fujitsu_sync(new.id, 'assign_preparer');
  end if;

  if new.driver_name is distinct from old.driver_name
     and nullif(btrim(coalesce(new.driver_name, '')), '') is not null then
    perform public.enqueue_fujitsu_sync(new.id, 'assign_driver');
  end if;

  if new.status is distinct from old.status
     and lower(coalesce(new.status, '')) not in ('cancelled', 'canceled') then
    perform public.enqueue_fujitsu_sync(new.id, 'update_status');
  end if;

  return new;
end;
$$;

-- Drop any pending queue rows that already point at external/SKIPPED orders.
delete from public.fujitsu_sync_queue q
using public.orders o
where q.order_id = o.id
  and q.status = 'pending'
  and (
    lower(coalesce(o.order_source, '')) = 'external'
    or upper(btrim(coalesce(o.fujitsu_order_id, ''))) = 'SKIPPED'
  );

notify pgrst, 'reload schema';
