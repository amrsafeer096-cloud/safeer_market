-- Same-day customer orders for «طلبات اليوم» read-only tabs in تلقي الطلبات.
-- Returns full order headers + lines (barcode, notes, price_at_time).

create or replace function public.customer_orders_today(
  p_pos_customer_id bigint default null,
  p_user_id uuid default null,
  p_phone text default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  digits text := nullif(public.normalize_egyptian_phone(p_phone), '');
  day_start timestamptz;
  day_end timestamptz;
  result jsonb := '[]'::jsonb;
begin
  if not public.is_order_taker() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if p_pos_customer_id is null and p_user_id is null and digits is null then
    return '[]'::jsonb;
  end if;

  day_start := date_trunc(
    'day',
    timezone('Africa/Cairo', now())
  ) at time zone 'Africa/Cairo';
  day_end := day_start + interval '1 day';

  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb)
  into result
  from (
    select
      o.id as order_id,
      o.fujitsu_order_id,
      o.pos_receipt_number,
      o.created_at,
      coalesce(o.total_amount, 0) as total_amount,
      coalesce(o.delivery_fee, 0) as delivery_fee,
      o.status,
      o.taker_name,
      o.preparer_name,
      o.driver_name,
      o.payment_method,
      o.customer_name,
      o.customer_phone,
      o.address_details,
      o.admin_note,
      o.prep_completed_at,
      (
        select coalesce(
          jsonb_agg(
            jsonb_build_object(
              'product_id', oi.product_id,
              'quantity', oi.quantity,
              'weight_in_grams', oi.weight_in_grams,
              'price_at_time', oi.price_at_time,
              'notes', oi.notes,
              'name', p.name,
              'barcode', p.barcode,
              'price', coalesce(oi.price_at_time, p.price),
              'discount_price', case
                when oi.price_at_time is not null then null
                else p.discount_price
              end,
              'image_url', p.image_url,
              'unit', p.unit,
              'stock_quantity', p.stock_quantity,
              'is_active', p.is_active,
              'is_weight_based', coalesce(p.is_weight_based, false)
            )
            order by coalesce(p.name, '')
          ),
          '[]'::jsonb
        )
        from public.order_items oi
        left join public.products p on p.id = oi.product_id
        where oi.order_id = o.id
      ) as items
    from public.orders o
    where o.created_at >= day_start
      and o.created_at < day_end
      and lower(btrim(coalesce(o.status, ''))) not in ('cancelled', 'canceled')
      and (
        (p_pos_customer_id is not null and o.pos_customer_id = p_pos_customer_id)
        or (p_user_id is not null and o.user_id = p_user_id)
        or (
          digits is not null
          and public.normalize_egyptian_phone(o.customer_phone) = digits
        )
      )
    order by o.created_at desc
  ) x;

  return coalesce(result, '[]'::jsonb);
end;
$$;

revoke execute on function public.customer_orders_today(bigint, uuid, text)
  from public, anon;
grant execute on function public.customer_orders_today(bigint, uuid, text)
  to authenticated;

-- Include item notes + admin_note on the existing past-order detail RPC.
create or replace function public.phone_order_customer_order_detail(
  p_order_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  r_order public.orders%rowtype;
  r_items jsonb;
begin
  if not public.is_order_taker() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;

  select * into r_order from public.orders where id = p_order_id;
  if not found then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'product_id', oi.product_id,
        'quantity', oi.quantity,
        'weight_in_grams', oi.weight_in_grams,
        'price_at_time', oi.price_at_time,
        'notes', oi.notes,
        'name', p.name,
        'barcode', p.barcode,
        'price', coalesce(oi.price_at_time, p.price),
        'discount_price', case
          when oi.price_at_time is not null then null
          else p.discount_price
        end,
        'image_url', p.image_url,
        'unit', p.unit,
        'stock_quantity', p.stock_quantity,
        'is_active', p.is_active,
        'is_weight_based', coalesce(p.is_weight_based, false)
      )
      order by coalesce(p.name, '')
    ),
    '[]'::jsonb
  )
  into r_items
  from public.order_items oi
  left join public.products p on p.id = oi.product_id
  where oi.order_id = r_order.id;

  return jsonb_build_object(
    'order_id', r_order.id,
    'fujitsu_order_id', r_order.fujitsu_order_id,
    'pos_receipt_number', r_order.pos_receipt_number,
    'created_at', r_order.created_at,
    'total_amount', coalesce(r_order.total_amount, 0),
    'delivery_fee', coalesce(r_order.delivery_fee, 0),
    'status', r_order.status,
    'taker_name', r_order.taker_name,
    'preparer_name', r_order.preparer_name,
    'driver_name', r_order.driver_name,
    'payment_method', r_order.payment_method,
    'customer_name', r_order.customer_name,
    'customer_phone', r_order.customer_phone,
    'address_details', r_order.address_details,
    'admin_note', r_order.admin_note,
    'prep_completed_at', r_order.prep_completed_at,
    'items', r_items
  );
end;
$$;

revoke execute on function public.phone_order_customer_order_detail(uuid)
  from public, anon;
grant execute on function public.phone_order_customer_order_detail(uuid)
  to authenticated;

notify pgrst, 'reload schema';
