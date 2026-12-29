-- Partial quantity / weight substitutions + role guard on decisions.
-- Quantities use the item's own unit: pieces, or grams for weighted items.
-- Safe additive only. No DROP / DELETE / TRUNCATE.

alter table public.order_item_alternatives
  add column if not exists available_original_qty numeric not null default 0,
  add column if not exists proposed_substitute_qty numeric;

-- price_at_time is the charged line price for weighted lines.
create or replace function public._recalc_order_total(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  items_total numeric := 0;
begin
  select coalesce(sum(oi.price_at_time * oi.quantity), 0)
  into items_total
  from public.order_items oi
  where oi.order_id = p_order_id;

  update public.orders o
  set total_amount = greatest(
    0,
    round(items_total + coalesce(o.delivery_fee, 0) - coalesce(o.points_discount, 0), 2)
  )
  where o.id = p_order_id;
end;
$$;

-- Active dashboard staff role for this request (x-staff-id first, since
-- several staff can share one device auth user).
create or replace function public._active_staff_role()
returns text
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  hdr text;
  found_role text;
begin
  begin
    hdr := nullif(btrim(coalesce(
      current_setting('request.headers', true)::json ->> 'x-staff-id', '')), '');
  exception when others then
    hdr := null;
  end;
  if hdr ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select public._staff_normalize_role(s.role) into found_role
    from public.staff s
    where s.id = hdr::uuid and coalesce(s.is_active, true);
    if found_role is not null then
      return found_role;
    end if;
  end if;
  select public._staff_normalize_role(d.staff_role) into found_role
  from public.device_staff_sessions d
  where d.auth_user_id = auth.uid()
  limit 1;
  return found_role;
end;
$$;

create or replace function public._can_decide_alternative(p_order_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  staff_role text;
begin
  if coalesce(auth.role(), '') = 'service_role' then
    return true;
  end if;
  -- Staff shift first: shared devices can own phone orders.
  staff_role := public._active_staff_role();
  if staff_role is not null then
    return staff_role in ('admin', 'taker');
  end if;
  if exists (
    select 1 from public.orders o
    where o.id = p_order_id and o.user_id is not null and o.user_id = auth.uid()
  ) then
    return true;
  end if;
  return public.is_admin() or exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role in ('admin', 'cashier')
      and not coalesce(p.staff_disabled, false)
  );
end;
$$;

revoke all on function public._active_staff_role() from public, anon;
revoke all on function public._can_decide_alternative(uuid) from public, anon;

create or replace function public.suggest_order_item_alternatives_partial(
  p_order_id uuid,
  p_order_item_id uuid,
  p_products jsonb,
  p_staff_id text default null,
  p_available_original_qty numeric default 0,
  p_proposed_substitute_qty numeric default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  item public.order_items%rowtype;
  requested numeric;
  avail numeric := coalesce(p_available_original_qty, 0);
  new_id uuid;
begin
  select * into item from public.order_items
  where id = p_order_item_id and order_id = p_order_id;
  if not found then
    raise exception 'order_item_not_found' using errcode = '22023';
  end if;
  requested := case when coalesce(item.weight_in_grams, 0) > 0
    then item.weight_in_grams else item.quantity end;
  if avail < 0 or avail >= requested then
    raise exception 'invalid_available_qty' using errcode = '22023';
  end if;
  if p_proposed_substitute_qty is not null and p_proposed_substitute_qty <= 0 then
    raise exception 'invalid_substitute_qty' using errcode = '22023';
  end if;

  new_id := public.suggest_order_item_alternatives(
    p_order_id, p_order_item_id, p_products, p_staff_id
  );
  update public.order_item_alternatives
  set available_original_qty = avail,
      proposed_substitute_qty = p_proposed_substitute_qty
  where id = new_id;
  return new_id;
end;
$$;

create or replace function public.resolve_order_item_alternative(
  p_alternative_id uuid,
  p_product_id uuid,
  p_kept_original_qty numeric default null,
  p_substitute_qty numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  alt public.order_item_alternatives%rowtype;
  product public.products%rowtype;
  item public.order_items%rowtype;
  suggestion jsonb;
  orig_weighted boolean;
  sub_weighted boolean;
  requested numeric;
  kept numeric;
  missing numeric;
  sub_qty numeric;
  sub_price numeric;
  sub_grams numeric;
  sub_pieces integer;
  new_item_id uuid;
begin
  select * into alt from public.order_item_alternatives
  where id = p_alternative_id for update;
  if not found or alt.status <> 'pending' then
    raise exception 'alternative_not_pending' using errcode = '22023';
  end if;
  if not public._can_decide_alternative(alt.order_id) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  select e into suggestion
  from jsonb_array_elements(alt.suggested_products) e
  where coalesce(e ->> 'product_id', e ->> 'id') = p_product_id::text
  limit 1;
  if suggestion is null then
    raise exception 'product_not_in_suggestions' using errcode = '22023';
  end if;

  select * into product from public.products where id = p_product_id;
  if not found then
    raise exception 'product_not_found' using errcode = '22023';
  end if;

  select * into item from public.order_items
  where id = alt.original_order_item_id for update;
  if not found then
    raise exception 'order_item_not_found' using errcode = '22023';
  end if;

  orig_weighted := coalesce(item.weight_in_grams, 0) > 0;
  requested := case when orig_weighted then item.weight_in_grams
    else greatest(item.quantity, 1) end;
  kept := round(coalesce(p_kept_original_qty, alt.available_original_qty, 0));
  if kept < 0 or kept >= requested then
    raise exception 'invalid_available_qty' using errcode = '22023';
  end if;
  missing := requested - kept;

  sub_weighted := coalesce(
    (suggestion ->> 'is_weight')::boolean,
    product.is_weight_based,
    false
  );
  sub_qty := round(coalesce(
    p_substitute_qty,
    nullif(suggestion ->> 'proposed_qty', '')::numeric,
    alt.proposed_substitute_qty,
    case
      when sub_weighted = orig_weighted then missing
      when sub_weighted then 250
      else 1
    end
  ));
  if sub_qty <= 0 or (not sub_weighted and sub_qty > 999) then
    raise exception 'invalid_substitute_qty' using errcode = '22023';
  end if;

  if sub_weighted then
    sub_grams := sub_qty;
    sub_pieces := 1;
    sub_price := round(product.price * sub_qty / 1000.0, 2);
  else
    sub_grams := null;
    sub_pieces := sub_qty::integer;
    sub_price := product.price;
  end if;

  if kept > 0 then
    -- Partial: shrink the original line in place (is_prepared untouched).
    if orig_weighted then
      update public.order_items
      set weight_in_grams = kept,
          price_at_time = round(item.price_at_time * kept / requested, 2)
      where id = item.id;
    else
      update public.order_items set quantity = kept::integer where id = item.id;
    end if;
    insert into public.order_items (
      order_id, product_id, quantity, price_at_time, weight_in_grams, is_prepared
    ) values (
      alt.order_id, product.id, sub_pieces, sub_price, sub_grams, false
    ) returning id into new_item_id;
  else
    update public.order_items
    set product_id = product.id,
        price_at_time = sub_price,
        weight_in_grams = sub_grams,
        quantity = sub_pieces
    where id = item.id;
    new_item_id := item.id;
  end if;

  update public.order_item_alternatives
  set status = 'selected',
      selected_product_id = product.id,
      available_original_qty = kept,
      proposed_substitute_qty = sub_qty
  where id = alt.id;

  perform public._recalc_order_total(alt.order_id);
  return jsonb_build_object(
    'order_id', alt.order_id,
    'item_id', new_item_id,
    'partial', kept > 0,
    'total_amount', (select o.total_amount from public.orders o where o.id = alt.order_id)
  );
end;
$$;

create or replace function public.select_order_item_alternative(
  p_alternative_id uuid,
  p_product_id uuid
)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  perform public.resolve_order_item_alternative(p_alternative_id, p_product_id);
end;
$$;

create or replace function public.remove_order_item_with_alternative(p_alternative_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  alt public.order_item_alternatives%rowtype;
begin
  select * into alt from public.order_item_alternatives
  where id = p_alternative_id for update;
  if not found or alt.status <> 'pending' then
    raise exception 'alternative_not_pending' using errcode = '22023';
  end if;
  if not public._can_decide_alternative(alt.order_id) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  update public.order_item_alternatives
  set status = 'removed'
  where id = alt.id;

  delete from public.order_items where id = alt.original_order_item_id;

  perform public._recalc_order_total(alt.order_id);
end;
$$;

create or replace function public.reject_order_item_alternative(p_alternative_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  alt public.order_item_alternatives%rowtype;
begin
  select * into alt from public.order_item_alternatives
  where id = p_alternative_id for update;
  if not found or alt.status <> 'pending' then
    raise exception 'alternative_not_pending' using errcode = '22023';
  end if;
  if not public._can_decide_alternative(alt.order_id) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  update public.order_item_alternatives
  set status = 'rejected'
  where id = alt.id
    and status = 'pending';
end;
$$;

revoke all on function public.suggest_order_item_alternatives_partial(uuid, uuid, jsonb, text, numeric, numeric) from public, anon;
grant execute on function public.suggest_order_item_alternatives_partial(uuid, uuid, jsonb, text, numeric, numeric) to authenticated, service_role;
revoke all on function public.resolve_order_item_alternative(uuid, uuid, numeric, numeric) from public, anon;
grant execute on function public.resolve_order_item_alternative(uuid, uuid, numeric, numeric) to authenticated, service_role;

notify pgrst, 'reload schema';
