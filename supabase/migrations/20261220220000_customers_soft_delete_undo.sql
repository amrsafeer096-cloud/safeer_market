-- «إدارة النظام ← العملاء»: view / edit / soft delete + restore, and the
-- Reception «تراجع عن آخر طلب» audit columns.
--
-- Additive only: ADD COLUMN IF NOT EXISTS, CREATE OR REPLACE FUNCTION (same
-- signatures / return types as live), new functions, GRANT EXECUTE.
-- Soft-deleted customers keep their row (orders / invoices / reports stay
-- intact) but disappear from every customer list and Reception search.

alter table public.pos_customers
  add column if not exists is_deleted boolean not null default false,
  add column if not exists deleted_at timestamptz,
  add column if not exists deleted_by text;

create index if not exists pos_customers_deleted_idx
  on public.pos_customers (deleted_at desc)
  where is_deleted;

-- Who cancelled an order and when (Reception undo writes both).
alter table public.orders
  add column if not exists cancelled_by text,
  add column if not exists cancelled_at timestamptz;

-- ---------------------------------------------------------------------------
-- Shift-aware permission: an active `staff_login` device session decides by
-- the staff member's own flags (admin role = all); otherwise the signed-in
-- profile's `has_permission` (admins + warehouse/cashier grants).
-- ---------------------------------------------------------------------------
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
begin
  if auth.uid() is null then
    return false;
  end if;

  select d.staff_id, public._staff_normalize_role(d.staff_role)
    into shift_staff, shift_role
  from public.device_staff_sessions d
  where d.auth_user_id = auth.uid()
  limit 1;

  if found and shift_staff is not null then
    if shift_role = 'admin' then
      return true;
    end if;
    return p_key = any (public.staff_member_permissions(shift_staff));
  end if;

  return public.has_permission(p_key);
end;
$$;

create or replace function public.can_view_customers()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.is_order_taker()
      or public.staff_shift_allows('manage_customers')
      or public.staff_shift_allows('delete_customers');
$$;

-- ---------------------------------------------------------------------------
-- Admin list: same columns as before, soft-deleted rows excluded.
-- ---------------------------------------------------------------------------
create or replace function public.admin_search_customers(
  p_query text default ''::text,
  p_limit integer default 40
)
returns table(
  id bigint, full_name text, phone text, phone2 text, address text,
  zone text, customer_type text, governorate text, city text,
  building text, floor text, apartment text,
  latitude double precision, longitude double precision,
  orders_count bigint, total_spent numeric,
  last_order_at timestamp with time zone
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  q text := btrim(coalesce(p_query, ''));
  digits text := public.normalize_egyptian_phone(p_query);
  lim integer := least(greatest(coalesce(p_limit, 40), 1), 100);
begin
  if not public.can_view_customers() then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  return query
  with ranked as (
    select
      c.*,
      row_number() over (
        partition by public.normalize_egyptian_phone(c.phone)
        order by
          (c.fujitsu_customer_no is not null) desc,
          (c.profile_id is not null) desc,
          c.last_seen desc nulls last,
          c.id desc
      ) as rn
    from public.pos_customers c
    where not coalesce(c.is_deleted, false)
      and (q = ''
       or c.full_name ilike '%' || q || '%'
       or c.address ilike '%' || q || '%'
       or (length(digits) >= 3
           and (c.phone like '%' || digits || '%'
                or coalesce(c.phone2, '') like '%' || digits || '%'
                or coalesce(c.phone3, '') like '%' || digits || '%')))
  )
  select
    r.id::bigint,
    r.full_name::text,
    r.phone::text,
    public.distinct_customer_phone(r.phone, r.phone2),
    r.address::text,
    r.zone::text,
    r.customer_type::text,
    r.governorate::text,
    r.city::text,
    r.building::text,
    r.floor::text,
    r.apartment::text,
    r.latitude,
    r.longitude,
    s.cnt,
    s.spent,
    s.last_at
  from ranked r
  left join lateral (
    select count(*)::bigint as cnt,
           coalesce(sum(o.total_amount)
             filter (where o.status <> 'cancelled'), 0)::numeric as spent,
           max(o.created_at) as last_at
    from public.orders o
    where o.pos_customer_id = r.id
       or (r.profile_id is not null and o.user_id = r.profile_id)
  ) s on true
  where r.rn = 1
  order by case when q = '' then r.last_seen end desc nulls last,
           r.full_name
  limit lim;
end;
$function$;

-- «عرض العملاء المحذوفين».
create or replace function public.admin_deleted_customers(
  p_query text default '',
  p_limit integer default 100
)
returns table(
  id bigint, full_name text, phone text, address text, zone text,
  deleted_at timestamptz, deleted_by text, orders_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  q text := btrim(coalesce(p_query, ''));
  digits text := public.normalize_egyptian_phone(p_query);
  lim integer := least(greatest(coalesce(p_limit, 100), 1), 300);
begin
  if not public.can_view_customers() then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  return query
  select
    c.id::bigint,
    c.full_name::text,
    c.phone::text,
    c.address::text,
    c.zone::text,
    c.deleted_at,
    c.deleted_by,
    (select count(*)::bigint from public.orders o
      where o.pos_customer_id = c.id
         or (c.profile_id is not null and o.user_id = c.profile_id))
  from public.pos_customers c
  where coalesce(c.is_deleted, false)
    and (q = ''
      or c.full_name ilike '%' || q || '%'
      or (length(digits) >= 3
          and (c.phone like '%' || digits || '%'
               or coalesce(c.phone2, '') like '%' || digits || '%')))
  order by c.deleted_at desc nulls last, c.id desc
  limit lim;
end;
$function$;

-- Full row + order stats for «بيانات وتعديل العميل».
create or replace function public.admin_customer_profile(p_customer_id bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  c public.pos_customers;
  stats jsonb;
begin
  if not public.can_view_customers() then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  select * into c from public.pos_customers x where x.id = p_customer_id;
  if not found then
    raise exception 'customer_not_found' using errcode = 'P0002';
  end if;

  select jsonb_build_object(
           'orders_count', count(*),
           'total_spent', coalesce(sum(o.total_amount)
             filter (where o.status <> 'cancelled'), 0),
           'last_order_at', max(o.created_at)
         )
    into stats
  from public.orders o
  where o.pos_customer_id = c.id
     or (c.profile_id is not null and o.user_id = c.profile_id);

  return to_jsonb(c)
    || stats
    || jsonb_build_object('is_app_account', c.profile_id is not null);
end;
$function$;

-- Customers holding [p_phone] in any slot (duplicate warning / deleted
-- prompt in «إضافة عميل»).
create or replace function public.admin_find_customers_by_phone(
  p_phone text,
  p_exclude_id bigint default null
)
returns table(
  id bigint, full_name text, phone text, is_deleted boolean,
  deleted_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  digits text := public.normalize_customer_phone(p_phone);
begin
  if not (public.can_view_customers()
          or public.staff_shift_allows('receive_orders')
          or public.staff_shift_allows('can_receive_orders')) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if coalesce(digits, '') = '' then
    return;
  end if;

  return query
  select c.id::bigint, c.full_name::text, c.phone::text,
         coalesce(c.is_deleted, false), c.deleted_at
  from public.pos_customers c
  where (p_exclude_id is null or c.id <> p_exclude_id)
    and (public.normalize_customer_phone(c.phone) = digits
      or public.normalize_customer_phone(coalesce(c.phone2, '')) = digits
      or public.normalize_customer_phone(coalesce(c.phone3, '')) = digits
      or public.normalize_customer_phone(coalesce(c.phone4, '')) = digits
      or public.normalize_customer_phone(coalesce(c.phone5, '')) = digits)
  order by coalesce(c.is_deleted, false), c.last_seen desc nulls last, c.id desc
  limit 10;
end;
$function$;

-- ---------------------------------------------------------------------------
-- Writes
-- ---------------------------------------------------------------------------

-- Text params: null = keep, '' = clear. Phones are replaced as a set.
create or replace function public.admin_update_customer(
  p_customer_id bigint,
  p_full_name text default null,
  p_phone text default null,
  p_phone2 text default null,
  p_phone3 text default null,
  p_phone4 text default null,
  p_phone5 text default null,
  p_area text default null,
  p_street text default null,
  p_address text default null,
  p_building text default null,
  p_floor text default null,
  p_apartment text default null,
  p_landmark text default null,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  c public.pos_customers;
  packed text[];
  has_phones boolean := p_phone is not null;
  addr text;
begin
  if not (public.is_admin() or public.staff_shift_allows('manage_customers')) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_full_name is not null and btrim(p_full_name) = '' then
    raise exception 'name_required' using errcode = '22023';
  end if;

  select * into c from public.pos_customers x where x.id = p_customer_id;
  if not found then
    raise exception 'customer_not_found' using errcode = 'P0002';
  end if;

  if has_phones then
    packed := public.pack_customer_phones(
      p_phone,
      nullif(btrim(coalesce(p_phone2, '')), ''),
      nullif(btrim(coalesce(p_phone3, '')), ''),
      nullif(btrim(coalesce(p_phone4, '')), ''),
      nullif(btrim(coalesce(p_phone5, '')), '')
    );
    if coalesce(array_length(packed, 1), 0) < 1 then
      raise exception 'invalid_phone' using errcode = '22023';
    end if;
  end if;

  addr := case
    when p_address is null then c.address
    else nullif(btrim(p_address), '')
  end;

  update public.pos_customers x
  set full_name = coalesce(nullif(btrim(coalesce(p_full_name, '')), ''), x.full_name),
      phone = case when has_phones then packed[1] else x.phone end,
      phone2 = case when has_phones then packed[2] else x.phone2 end,
      phone3 = case when has_phones then packed[3] else x.phone3 end,
      phone4 = case when has_phones then packed[4] else x.phone4 end,
      phone5 = case when has_phones then packed[5] else x.phone5 end,
      zone = case when p_area is null then x.zone else nullif(btrim(p_area), '') end,
      area = case when p_area is null then x.area else nullif(btrim(p_area), '') end,
      street = case when p_street is null then x.street else nullif(btrim(p_street), '') end,
      address = addr,
      building = case when p_building is null then x.building else nullif(btrim(p_building), '') end,
      floor = case when p_floor is null then x.floor else nullif(btrim(p_floor), '') end,
      apartment = case when p_apartment is null then x.apartment else nullif(btrim(p_apartment), '') end,
      landmark = case when p_landmark is null then x.landmark else nullif(btrim(p_landmark), '') end,
      notes = case when p_notes is null then x.notes else nullif(btrim(p_notes), '') end,
      synced_to_fujitsu = false,
      last_seen = now()::timestamp
  where x.id = p_customer_id
  returning * into c;

  return to_jsonb(c);
end;
$function$;

create or replace function public.admin_soft_delete_customer(
  p_customer_id bigint,
  p_actor_name text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  c public.pos_customers;
begin
  if not (public.is_admin() or public.staff_shift_allows('delete_customers')) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  update public.pos_customers x
  set is_deleted = true,
      deleted_at = coalesce(x.deleted_at, now()),
      deleted_by = coalesce(nullif(btrim(coalesce(p_actor_name, '')), ''),
                            x.deleted_by, 'غير معروف')
  where x.id = p_customer_id
  returning * into c;
  if not found then
    raise exception 'customer_not_found' using errcode = 'P0002';
  end if;

  return jsonb_build_object(
    'id', c.id, 'full_name', c.full_name,
    'deleted_at', c.deleted_at, 'deleted_by', c.deleted_by
  );
end;
$function$;

create or replace function public.admin_restore_customer(p_customer_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  c public.pos_customers;
begin
  if not (public.is_admin()
          or public.staff_shift_allows('delete_customers')
          or public.staff_shift_allows('manage_customers')) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  update public.pos_customers x
  set is_deleted = false,
      deleted_at = null,
      deleted_by = null,
      last_seen = now()::timestamp
  where x.id = p_customer_id
  returning * into c;
  if not found then
    raise exception 'customer_not_found' using errcode = 'P0002';
  end if;

  return to_jsonb(c);
end;
$function$;

-- ---------------------------------------------------------------------------
-- Reception search: soft-deleted customers never match. A deleted row still
-- hides its linked app profile from the «app only» branch.
-- ---------------------------------------------------------------------------
create or replace function public.search_phone_order_customers(
  p_query text,
  p_limit integer default 20
)
returns table(
  source text, user_id uuid, pos_customer_id bigint, full_name text,
  phone text, phone2 text, phone3 text, notes text, address text,
  zone text, fujitsu_zone_id text, fujitsu_customer_no bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  q text := btrim(coalesce(p_query, ''));
  digits text := public.normalize_egyptian_phone(p_query);
  by_phone boolean;
  by_fujitsu boolean;
  name_like text;
  lim integer := least(greatest(coalesce(p_limit, 20), 1), 50);
begin
  if not public.is_order_taker() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if length(q) < 2 then
    return;
  end if;
  by_phone := length(digits) >= 3 and q !~ '[^\d\s+()-]';
  by_fujitsu := length(regexp_replace(q, '\D', '', 'g')) >= 4
               and q !~ '[^\d\s+()-]';
  name_like := '%' || replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%';

  return query
  with pos_hits as (
    select
      c.*,
      coalesce(c.profile_id, p_by_phone.id) as linked_user_id,
      row_number() over (
        partition by public.normalize_egyptian_phone(c.phone)
        order by
          (c.fujitsu_customer_no is not null) desc,
          (c.profile_id is not null) desc,
          c.last_seen desc nulls last,
          c.id desc
      ) as rn
    from public.pos_customers c
    left join public.profiles p_by_phone
      on c.profile_id is null
     and public.normalize_egyptian_phone(p_by_phone.phone)
       = public.normalize_egyptian_phone(c.phone)
    where not coalesce(c.is_deleted, false)
      and case
      when by_phone or by_fujitsu then
        (
          by_phone and (
            c.phone like digits || '%'
            or coalesce(c.phone2, '') like digits || '%'
            or coalesce(c.phone3, '') like digits || '%'
          )
        )
        or (
          by_fujitsu and c.fujitsu_customer_no is not null
          and c.fujitsu_customer_no::text like '%'
            || regexp_replace(q, '\D', '', 'g') || '%'
        )
      else c.full_name ilike name_like
    end
  ),
  pos_unique as (
    select * from pos_hits where rn = 1 limit lim
  ),
  app_only as (
    select p.*
    from public.profiles p
    where case
      when by_phone then public.normalize_egyptian_phone(p.phone)
                        like '%' || digits || '%'
      else p.full_name ilike name_like
    end
      and not exists (
        select 1 from public.pos_customers c
        where c.profile_id = p.id
           or public.normalize_egyptian_phone(c.phone)
              = public.normalize_egyptian_phone(p.phone)
           or coalesce(c.phone2, '') = public.normalize_egyptian_phone(p.phone)
           or coalesce(c.phone3, '') = public.normalize_egyptian_phone(p.phone)
      )
    limit lim
  )
  select
    case when pu.linked_user_id is not null then 'app' else 'pos' end,
    pu.linked_user_id,
    pu.id,
    pu.full_name,
    pu.phone,
    public.distinct_customer_phone(pu.phone, pu.phone2),
    public.distinct_customer_phone(
      pu.phone,
      public.distinct_customer_phone(coalesce(pu.phone2, ''), pu.phone3)
    ),
    pu.notes,
    pu.address,
    pu.zone,
    pu.fujitsu_zone_id,
    pu.fujitsu_customer_no
  from pos_unique pu
  union all
  select
    'app'::text,
    ao.id,
    null::bigint,
    ao.full_name,
    ao.phone,
    null::text,
    null::text,
    null::text,
    a.line,
    a.region,
    null::text,
    null::bigint
  from app_only ao
  left join lateral (
    select concat_ws('، ', nullif(ad.region, ''), nullif(ad.street, ''),
                     nullif(ad.building, '')) as line,
           ad.region
    from public.addresses ad
    where ad.user_id = ao.id
    order by ad.created_at desc
    limit 1
  ) a on true;
end;
$function$;

-- ---------------------------------------------------------------------------
-- «إضافة عميل»: a soft-deleted row with the same phone is never silently
-- reused (the dashboard asks to restore it first); a new row is created.
-- ---------------------------------------------------------------------------
create or replace function public.create_phone_order_customer(
  p_full_name text,
  p_phone text,
  p_address text default null::text,
  p_zone text default null::text,
  p_phone2 text default null::text,
  p_customer_type text default 'regular'::text,
  p_governorate text default null::text,
  p_city text default null::text,
  p_building text default null::text,
  p_floor text default null::text,
  p_apartment text default null::text,
  p_latitude double precision default null::double precision,
  p_longitude double precision default null::double precision,
  p_fujitsu_zone_id text default null::text,
  p_phone3 text default null::text,
  p_notes text default null::text,
  p_branch text default null::text,
  p_phone4 text default null::text,
  p_phone5 text default null::text,
  p_street text default null::text,
  p_landmark text default null::text
)
returns table(
  source text, user_id uuid, pos_customer_id bigint, full_name text,
  phone text, phone2 text, phone3 text, phone4 text, phone5 text,
  notes text, address text, zone text, fujitsu_zone_id text,
  fujitsu_customer_no bigint
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  packed text[];
  digits text;
  ctype text := lower(btrim(coalesce(p_customer_type, 'regular')));
  zone_id text := nullif(btrim(coalesce(p_fujitsu_zone_id, '')), '');
  customer public.pos_customers;
  addr_line text := nullif(btrim(coalesce(p_address, '')), '');
begin
  if not public.is_order_taker() then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if btrim(coalesce(p_full_name, '')) = '' then
    raise exception 'name_required' using errcode = '22023';
  end if;

  packed := public.pack_customer_phones(p_phone, p_phone2, p_phone3, p_phone4, p_phone5);
  if coalesce(array_length(packed, 1), 0) < 1 then
    raise exception 'invalid_phone' using errcode = '22023';
  end if;
  digits := public.normalize_customer_phone(packed[1]);
  if digits = '' then
    raise exception 'invalid_phone' using errcode = '22023';
  end if;

  if ctype not in ('regular', 'vip') then
    raise exception 'invalid_customer_type' using errcode = '22023';
  end if;
  if (p_latitude is null) <> (p_longitude is null)
     or p_latitude not between -90 and 90
     or p_longitude not between -180 and 180 then
    raise exception 'invalid_location' using errcode = '22023';
  end if;
  if zone_id is not null and not exists (
    select 1 from public.delivery_zones z
    where z.fujitsu_zone_id::text = zone_id
  ) then
    raise exception 'invalid_zone' using errcode = '22023';
  end if;

  if addr_line is null then
    addr_line := public.compose_fujitsu_address(
      p_building, p_street, p_landmark, p_floor, p_apartment,
      p_zone, p_city, p_governorate
    );
  end if;

  select * into customer
  from public.pos_customers c
  where not coalesce(c.is_deleted, false)
    and (public.normalize_customer_phone(c.phone) = digits
     or public.normalize_customer_phone(coalesce(c.phone2, '')) = digits
     or public.normalize_customer_phone(coalesce(c.phone3, '')) = digits
     or public.normalize_customer_phone(coalesce(c.phone4, '')) = digits
     or public.normalize_customer_phone(coalesce(c.phone5, '')) = digits)
  order by
    (c.fujitsu_customer_no is not null) desc,
    c.last_seen desc nulls last,
    c.id desc
  limit 1;

  if not found then
    insert into public.pos_customers (
      id, full_name, phone, address, zone, source_system, last_seen,
      phone2, phone3, phone4, phone5, notes, customer_type, governorate, city,
      building, street, landmark, floor, apartment, latitude, longitude,
      fujitsu_zone_id, synced_to_fujitsu
    )
    values (
      nextval('public.pos_customers_app_id_seq'),
      btrim(p_full_name),
      packed[1],
      addr_line,
      nullif(btrim(coalesce(p_zone, '')), ''),
      'safeer_app',
      now()::timestamp,
      packed[2], packed[3], packed[4], packed[5],
      nullif(btrim(coalesce(p_notes, '')), ''),
      ctype,
      nullif(btrim(coalesce(p_governorate, '')), ''),
      nullif(btrim(coalesce(p_city, '')), ''),
      nullif(btrim(coalesce(p_building, '')), ''),
      nullif(btrim(coalesce(p_street, '')), ''),
      nullif(btrim(coalesce(p_landmark, '')), ''),
      nullif(btrim(coalesce(p_floor, '')), ''),
      nullif(btrim(coalesce(p_apartment, '')), ''),
      p_latitude,
      p_longitude,
      zone_id,
      false
    )
    returning * into customer;

    if addr_line is not null or nullif(btrim(coalesce(p_zone, '')), '') is not null then
      insert into public.customer_addresses (
        pos_customer_id, address, zone, branch, governorate, city,
        building, street, landmark, floor, apartment, notes,
        latitude, longitude, fujitsu_zone_id,
        is_primary, synced_to_fujitsu
      ) values (
        customer.id,
        coalesce(addr_line, 'بدون عنوان'),
        nullif(btrim(coalesce(p_zone, '')), ''),
        nullif(btrim(coalesce(p_branch, '')), ''),
        nullif(btrim(coalesce(p_governorate, '')), ''),
        nullif(btrim(coalesce(p_city, '')), ''),
        nullif(btrim(coalesce(p_building, '')), ''),
        nullif(btrim(coalesce(p_street, '')), ''),
        nullif(btrim(coalesce(p_landmark, '')), ''),
        nullif(btrim(coalesce(p_floor, '')), ''),
        nullif(btrim(coalesce(p_apartment, '')), ''),
        nullif(btrim(coalesce(p_notes, '')), ''),
        p_latitude,
        p_longitude,
        zone_id,
        true,
        false
      );
    end if;
  else
    update public.pos_customers c
    set phone = packed[1],
        phone2 = packed[2],
        phone3 = packed[3],
        phone4 = packed[4],
        phone5 = packed[5],
        notes = coalesce(nullif(btrim(coalesce(p_notes, '')), ''), c.notes),
        customer_type = case when ctype = 'vip' then 'vip'
                             else c.customer_type end,
        governorate = coalesce(
          nullif(btrim(coalesce(p_governorate, '')), ''), c.governorate),
        city = coalesce(nullif(btrim(coalesce(p_city, '')), ''), c.city),
        building = coalesce(
          nullif(btrim(coalesce(p_building, '')), ''), c.building),
        street = coalesce(
          nullif(btrim(coalesce(p_street, '')), ''), c.street),
        landmark = coalesce(
          nullif(btrim(coalesce(p_landmark, '')), ''), c.landmark),
        floor = coalesce(nullif(btrim(coalesce(p_floor, '')), ''), c.floor),
        apartment = coalesce(
          nullif(btrim(coalesce(p_apartment, '')), ''), c.apartment),
        latitude = coalesce(p_latitude, c.latitude),
        longitude = coalesce(p_longitude, c.longitude),
        address = coalesce(c.address, addr_line),
        zone = coalesce(c.zone, nullif(btrim(coalesce(p_zone, '')), '')),
        fujitsu_zone_id = case
          when c.zone is null then coalesce(c.fujitsu_zone_id, zone_id)
          else c.fujitsu_zone_id
        end,
        synced_to_fujitsu = false,
        last_seen = now()::timestamp
    where c.id = customer.id
    returning * into customer;

    if addr_line is not null and not exists (
      select 1 from public.customer_addresses a
      where a.pos_customer_id = customer.id
        and a.address = addr_line
    ) then
      insert into public.customer_addresses (
        pos_customer_id, address, zone, branch, governorate, city,
        building, street, landmark, floor, apartment, notes,
        latitude, longitude, fujitsu_zone_id,
        is_primary, synced_to_fujitsu
      ) values (
        customer.id,
        addr_line,
        nullif(btrim(coalesce(p_zone, '')), ''),
        nullif(btrim(coalesce(p_branch, '')), ''),
        nullif(btrim(coalesce(p_governorate, '')), ''),
        nullif(btrim(coalesce(p_city, '')), ''),
        nullif(btrim(coalesce(p_building, '')), ''),
        nullif(btrim(coalesce(p_street, '')), ''),
        nullif(btrim(coalesce(p_landmark, '')), ''),
        nullif(btrim(coalesce(p_floor, '')), ''),
        nullif(btrim(coalesce(p_apartment, '')), ''),
        nullif(btrim(coalesce(p_notes, '')), ''),
        p_latitude,
        p_longitude,
        zone_id,
        not exists (
          select 1 from public.customer_addresses x
          where x.pos_customer_id = customer.id and x.is_primary
        ),
        false
      );
    end if;
  end if;

  return query select
    case when customer.profile_id is not null then 'app' else 'pos' end,
    customer.profile_id,
    customer.id,
    customer.full_name,
    customer.phone, customer.phone2, customer.phone3, customer.phone4, customer.phone5,
    customer.notes, customer.address, customer.zone, customer.fujitsu_zone_id,
    customer.fujitsu_customer_no;
end;
$function$;

grant execute on function public.staff_shift_allows(text) to authenticated;
grant execute on function public.can_view_customers() to authenticated;
grant execute on function public.admin_deleted_customers(text, integer) to authenticated;
grant execute on function public.admin_customer_profile(bigint) to authenticated;
grant execute on function public.admin_find_customers_by_phone(text, bigint) to authenticated;
grant execute on function public.admin_update_customer(
  bigint, text, text, text, text, text, text, text, text, text, text, text,
  text, text, text
) to authenticated;
grant execute on function public.admin_soft_delete_customer(bigint, text) to authenticated;
grant execute on function public.admin_restore_customer(bigint) to authenticated;

notify pgrst, 'reload schema';
