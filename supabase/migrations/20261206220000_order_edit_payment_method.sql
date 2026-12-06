-- «تعديل الطلب» can change the payment method too.
--
--   * apply_order_edit(order, items, payment_method default null): saves the
--     items and, when given, the new payment method in the same transaction.
--   * update_order_payment_method(order, method): payment-only edit; items
--     and items_updated_at stay untouched (no item re-sync to Fujitsu) and
--     the edit lock is released.
--
-- Values written to orders.payment_method (same ones the app already uses):
--   cash | cash_on_delivery  كاش عند الاستلام
--   visa_on_delivery         فيزا عند الاستلام
--   card                     بطاقة بنكية (فيزا/ماستركارد)
--   instapay                 إنستا باي (InstaPay)
-- The existing orders trigger already enqueues a Fujitsu `update_header`
-- sync whenever payment_method changes.
--
-- Only staff (admin / order taker) may change it; a customer editing their
-- own order keeps the method they chose at checkout.

-- Applies a payment change on an order row the caller already locked.
create or replace function public.apply_order_payment_change(
  p_order_id uuid,
  p_payment_method text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  r public.orders%rowtype;
  new_method text := lower(btrim(coalesce(p_payment_method, '')));
  old_canonical text;
  new_status text;
  is_staff_order boolean;
begin
  if new_method = '' then
    return;
  end if;
  if new_method = 'cash_on_delivery' then
    new_method := 'cash';
  end if;
  if new_method not in ('cash', 'visa_on_delivery', 'card', 'instapay') then
    raise exception 'invalid_payment_method' using errcode = '22023';
  end if;
  if not (public.is_admin() or public.is_order_taker()) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;

  select * into r from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;

  old_canonical := case lower(btrim(coalesce(r.payment_method, '')))
    when 'cash_on_delivery' then 'cash'
    else lower(btrim(coalesce(r.payment_method, '')))
  end;
  if old_canonical = new_method then
    return;
  end if;

  -- App orders keep the app's own spelling of «كاش عند الاستلام».
  is_staff_order :=
    lower(coalesce(r.order_source, '')) in ('phone', 'external');
  if new_method = 'cash' and not is_staff_order then
    new_method := 'cash_on_delivery';
  end if;

  new_status := r.payment_status;
  if new_method = 'instapay' then
    -- A transfer still has to be verified.
    if coalesce(r.payment_status, 'unpaid') not in ('paid', 'pending_verification') then
      new_status := 'pending_verification';
    end if;
  elsif old_canonical = 'instapay'
        and coalesce(r.payment_status, '') in ('pending_verification', 'failed') then
    new_status := 'unpaid';
  end if;

  update public.orders
  set payment_method = new_method,
      payment_status = new_status
  where id = p_order_id;
end;
$$;

revoke all on function public.apply_order_payment_change(uuid, text)
  from public, anon, authenticated;

-- The items edit, now optionally with a payment change.
drop function if exists public.apply_order_edit(uuid, jsonb);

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

    if grams is not null and grams > 0 then
      items_total := items_total + round(price * grams / 1000.0, 2);
    else
      items_total := items_total + (price * qty);
    end if;
    line_count := line_count + 1;
  end loop;

  fee := coalesce(r.delivery_fee, 0);

  update public.orders
  set total_amount = items_total + fee,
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
    'total_amount', items_total + fee,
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

-- Payment-only edit: no item rewrite, releases the edit lock.
create or replace function public.update_order_payment_method(
  p_order_id uuid,
  p_payment_method text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  r public.orders%rowtype;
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

  perform public.apply_order_payment_change(p_order_id, p_payment_method);

  update public.orders
  set is_being_edited = false,
      editing_started_by = null
  where id = p_order_id
  returning * into r;

  return jsonb_build_object(
    'order_id', r.id,
    'payment_method', r.payment_method,
    'payment_status', r.payment_status
  );
end;
$$;

revoke all on function public.update_order_payment_method(uuid, text)
  from public, anon;
grant execute on function public.update_order_payment_method(uuid, text)
  to authenticated;

notify pgrst, 'reload schema';
