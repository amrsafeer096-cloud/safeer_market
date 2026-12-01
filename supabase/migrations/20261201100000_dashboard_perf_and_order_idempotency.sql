-- Dashboard timeouts (57014) + phone-order double-submit protection.
-- Indexes for order/customer lookups after Fujitsu backfill; idempotency key
-- for «إتمام وتسجيل الطلب».

-- ---------- Indexes (IF NOT EXISTS — safe to re-run) ----------
create index if not exists orders_created_at_desc_idx
  on public.orders (created_at desc);

create index if not exists orders_status_created_at_desc_idx
  on public.orders (status, created_at desc);

create index if not exists orders_pos_customer_id_created_at_desc_idx
  on public.orders (pos_customer_id, created_at desc);

create index if not exists orders_customer_phone_idx
  on public.orders (customer_phone);

create index if not exists orders_fujitsu_order_id_idx
  on public.orders (fujitsu_order_id);

-- Pending Fujitsu sync (fujitsu_order_id IS NULL).
create index if not exists orders_fujitsu_pending_created_at_idx
  on public.orders (created_at)
  where fujitsu_order_id is null
    and status is distinct from 'cancelled'
    and status is distinct from 'canceled';

create index if not exists order_items_order_id_idx
  on public.order_items (order_id);

create index if not exists pos_customers_phone_idx
  on public.pos_customers (phone);

create index if not exists pos_customers_phone2_idx
  on public.pos_customers (phone2);

create index if not exists pos_customers_fujitsu_customer_no_idx
  on public.pos_customers (fujitsu_customer_no);

-- ---------- Idempotency for place_phone_order ----------
create table if not exists public.phone_order_submit_keys (
  id uuid primary key,
  order_id uuid not null references public.orders (id) on delete cascade,
  created_by uuid references auth.users (id),
  created_at timestamptz not null default now()
);

create index if not exists phone_order_submit_keys_created_at_idx
  on public.phone_order_submit_keys (created_at desc);

alter table public.phone_order_submit_keys enable row level security;

drop policy if exists "phone_order_submit_keys_staff_select"
  on public.phone_order_submit_keys;
create policy "phone_order_submit_keys_staff_select"
  on public.phone_order_submit_keys
  for select to authenticated
  using (public.is_order_taker() or public.is_admin());

-- Recreate place_phone_order with optional p_client_request_id (idempotent).
drop function if exists public.place_phone_order(
  uuid, bigint, text, text, text, text, jsonb, numeric, text, text, text,
  bigint, boolean, text);

drop function if exists public.place_phone_order(
  uuid, bigint, text, text, text, text, jsonb, numeric, text, text, text,
  bigint, boolean, text, uuid);

create or replace function public.place_phone_order(
  p_user_id uuid,
  p_pos_customer_id bigint,
  p_customer_name text,
  p_customer_phone text,
  p_address text,
  p_area text,
  p_items jsonb,
  p_delivery_fee numeric,
  p_payment_method text default 'cash',
  p_payment_status text default null,
  p_receipt_url text default null,
  p_fujitsu_address_id bigint default null,
  p_is_supplemental boolean default false,
  p_admin_note text default null,
  p_client_request_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  new_order_id uuid;
  item jsonb;
  product public.products;
  qty integer;
  grams integer;
  item_notes text;
  unit_price numeric;
  line_price numeric;
  items_total numeric := 0;
  taker text;
  method text := lower(btrim(coalesce(p_payment_method, 'cash')));
  receipt text := nullif(btrim(coalesce(p_receipt_url, '')), '');
  pay_status text;
  note text := nullif(btrim(coalesce(p_admin_note, '')), '');
  supplemental boolean := coalesce(p_is_supplemental, false);
begin
  if not public.is_order_taker() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;

  -- Idempotent replay: same client key returns the original order id.
  if p_client_request_id is not null then
    select order_id into new_order_id
    from public.phone_order_submit_keys
    where id = p_client_request_id;
    if found then
      return new_order_id;
    end if;
  end if;

  if p_user_id is null and p_pos_customer_id is null then
    raise exception 'customer_required' using errcode = '22023';
  end if;
  if jsonb_typeof(p_items) is distinct from 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'items_required' using errcode = '22023';
  end if;
  if p_delivery_fee is null or p_delivery_fee < 0 or p_delivery_fee > 500 then
    raise exception 'invalid_delivery_fee' using errcode = '22023';
  end if;
  if method not in ('cash', 'visa_on_delivery', 'instapay') then
    raise exception 'invalid_payment_method' using errcode = '22023';
  end if;
  if method = 'instapay' and receipt is null then
    raise exception 'receipt_required' using errcode = '22023';
  end if;
  pay_status := case when method = 'instapay' then 'paid' else 'unpaid' end;

  if supplemental and note is null then
    note := 'طلب ملحق';
  end if;

  select full_name into taker from public.profiles where id = auth.uid();

  insert into public.orders (
    user_id, pos_customer_id, customer_name, customer_phone,
    address_details, delivery_area, delivery_fee, total_amount,
    status, payment_method, payment_status, receipt_url,
    order_source, taker_name, fujitsu_address_id,
    is_supplemental, admin_note
  ) values (
    p_user_id, p_pos_customer_id,
    nullif(btrim(coalesce(p_customer_name, '')), ''),
    nullif(btrim(coalesce(p_customer_phone, '')), ''),
    nullif(btrim(coalesce(p_address, '')), ''),
    nullif(btrim(coalesce(p_area, '')), ''),
    p_delivery_fee, 0,
    'pending', method, pay_status,
    case when method = 'instapay' then receipt end,
    'phone', taker, p_fujitsu_address_id,
    supplemental, note
  )
  returning id into new_order_id;

  for item in select value from jsonb_array_elements(p_items) loop
    qty := (item ->> 'quantity')::integer;
    if qty is null or qty < 1 or qty > 999 then
      raise exception 'invalid_quantity' using errcode = '22023';
    end if;

    grams := null;
    if item ? 'weight_in_grams' and nullif(item ->> 'weight_in_grams', '') is not null then
      grams := (item ->> 'weight_in_grams')::integer;
      if grams is null or grams < 1 or grams > 999000 then
        raise exception 'invalid_weight' using errcode = '22023';
      end if;
      qty := 1;
    end if;

    select * into product
    from public.products
    where id = (item ->> 'product_id')::uuid;
    if not found then
      raise exception 'product_not_found' using errcode = 'P0002';
    end if;

    unit_price := case
      when product.discount_price > 0 and product.discount_price < product.price
        then product.discount_price
      else product.price
    end;

    if grams is not null then
      line_price := round(unit_price * grams / 1000.0, 2);
    else
      line_price := unit_price;
    end if;

    item_notes := nullif(btrim(coalesce(item ->> 'notes', '')), '');

    insert into public.order_items (
      order_id, product_id, quantity, price_at_time, weight_in_grams, notes
    ) values (
      new_order_id, product.id, qty, line_price, grams, item_notes
    );
    items_total := items_total + line_price * qty;
  end loop;

  update public.orders
  set total_amount = items_total + p_delivery_fee
  where id = new_order_id;

  if p_pos_customer_id is not null then
    update public.pos_customers
    set last_seen = now()::timestamp
    where id = p_pos_customer_id;
  end if;

  if p_client_request_id is not null then
    insert into public.phone_order_submit_keys (id, order_id, created_by)
    values (p_client_request_id, new_order_id, auth.uid())
    on conflict (id) do nothing;
  end if;

  return new_order_id;
end;
$$;

revoke execute on function public.place_phone_order(
  uuid, bigint, text, text, text, text, jsonb, numeric, text, text, text,
  bigint, boolean, text, uuid) from public, anon;
grant execute on function public.place_phone_order(
  uuid, bigint, text, text, text, text, jsonb, numeric, text, text, text,
  bigint, boolean, text, uuid) to authenticated;
