-- Reception batch (additive only — no DROP / DELETE / TRUNCATE).
--
-- 1. orders.taker_* from the staff member actually signed in on the PC
--    (header `x-staff-id` sent by the admin app), never the shared base
--    Auth profile.
-- 2. orders.delivered_at (+ cancelled_at) stamped when an order closes, so the
--    elapsed-minutes badge freezes at the real closing time.
-- 3. customer_addresses soft delete with default reassignment.

-- ---------------------------------------------------------------- 1. taker

create or replace function public.orders_apply_staff_taker()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  hdr text;
  sid uuid;
  sname text;
begin
  if coalesce(new.order_source, '') not in ('phone', 'external') then
    return new;
  end if;

  begin
    hdr := nullif(btrim(coalesce(
      current_setting('request.headers', true)::json ->> 'x-staff-id', '')), '');
  exception when others then
    hdr := null;
  end;
  if hdr ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    sid := hdr::uuid;
  end if;

  if sid is null then
    sid := new.taker_staff_id;
  end if;

  if sid is null and auth.uid() is not null then
    select d.staff_id into sid
    from public.device_staff_sessions d
    where d.auth_user_id = auth.uid();
  end if;

  if sid is null then
    return new;
  end if;

  select coalesce(nullif(btrim(s.name), ''), s.username)
  into sname
  from public.staff s
  where s.id = sid and coalesce(s.is_active, true);

  if sname is null then
    return new;
  end if;

  new.taker_staff_id := sid;
  new.taker_name := sname;
  return new;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_trigger
    where tgname = 'orders_apply_staff_taker'
      and tgrelid = 'public.orders'::regclass
  ) then
    create trigger orders_apply_staff_taker
      before insert on public.orders
      for each row execute function public.orders_apply_staff_taker();
  end if;
end;
$$;

-- --------------------------------------------------------- 2. closed at

alter table public.orders
  add column if not exists delivered_at timestamptz;

create or replace function public.stamp_order_closed_at()
returns trigger
language plpgsql
as $$
begin
  if new.status = 'delivered' and new.delivered_at is null
     and (tg_op = 'INSERT' or old.status is distinct from new.status) then
    new.delivered_at := now();
  end if;
  if new.status = 'cancelled' and new.cancelled_at is null
     and (tg_op = 'INSERT' or old.status is distinct from new.status) then
    new.cancelled_at := now();
  end if;
  return new;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_trigger
    where tgname = 'orders_stamp_closed_at'
      and tgrelid = 'public.orders'::regclass
  ) then
    create trigger orders_stamp_closed_at
      before insert or update of status on public.orders
      for each row execute function public.stamp_order_closed_at();
  end if;
end;
$$;

-- ------------------------------------------------ 3. address soft delete

alter table public.customer_addresses
  add column if not exists is_deleted boolean not null default false;
alter table public.customer_addresses
  add column if not exists deleted_at timestamptz;
alter table public.customer_addresses
  add column if not exists deleted_by text;

-- Hides [p_address_id]; the customer must keep at least one address. When the
-- default is removed, the oldest remaining address becomes the default.
create or replace function public.soft_delete_customer_address(
  p_address_id bigint,
  p_pos_customer_id bigint default null,
  p_user_id uuid default null,
  p_deleted_by text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  target public.customer_addresses;
  remaining int;
  promoted public.customer_addresses;
begin
  if not public.is_order_taker() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if p_pos_customer_id is null and p_user_id is null then
    raise exception 'customer_required' using errcode = '22023';
  end if;

  select * into target
  from public.customer_addresses a
  where a.id = p_address_id
    and not a.is_deleted
    and (
      (p_pos_customer_id is not null and a.pos_customer_id = p_pos_customer_id)
      or (p_user_id is not null and a.user_id = p_user_id)
    )
  for update;
  if not found then
    raise exception 'address_not_found' using errcode = 'P0002';
  end if;

  select count(*) into remaining
  from public.customer_addresses a
  where not a.is_deleted
    and a.id <> target.id
    and (
      (p_pos_customer_id is not null and a.pos_customer_id = p_pos_customer_id)
      or (p_user_id is not null and a.user_id = p_user_id)
    );
  if remaining = 0 then
    raise exception 'last_address' using errcode = '22023';
  end if;

  update public.customer_addresses
  set is_deleted = true,
      is_primary = false,
      deleted_at = now(),
      deleted_by = nullif(btrim(coalesce(p_deleted_by, '')), ''),
      updated_at = now()
  where id = target.id;

  if target.is_primary then
    select * into promoted
    from public.customer_addresses a
    where not a.is_deleted
      and (
        (p_pos_customer_id is not null and a.pos_customer_id = p_pos_customer_id)
        or (p_user_id is not null and a.user_id = p_user_id)
      )
    order by a.created_at, a.id
    limit 1;

    update public.customer_addresses
    set is_primary = true, updated_at = now()
    where id = promoted.id;

    if p_pos_customer_id is not null then
      update public.pos_customers
      set address = promoted.address,
          zone = promoted.zone,
          governorate = promoted.governorate,
          city = promoted.city,
          building = promoted.building,
          street = promoted.street,
          landmark = promoted.landmark,
          floor = promoted.floor,
          apartment = promoted.apartment,
          latitude = promoted.latitude,
          longitude = promoted.longitude,
          fujitsu_zone_id = coalesce(promoted.fujitsu_zone_id, fujitsu_zone_id)
      where id = p_pos_customer_id;
    end if;
  end if;

  return jsonb_build_object(
    'deleted_id', target.id,
    'promoted_id', promoted.id
  );
end;
$$;

revoke all on function public.soft_delete_customer_address(bigint, bigint, uuid, text) from public;
grant execute on function public.soft_delete_customer_address(bigint, bigint, uuid, text) to authenticated;

notify pgrst, 'reload schema';
