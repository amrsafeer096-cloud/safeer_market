-- Staff permissions live on the staff row (one source of truth).
-- Additive only: new columns, new revision table, CREATE OR REPLACE.
-- No DROP / DELETE / TRUNCATE.

alter table public.staff
  add column if not exists permissions jsonb not null default '[]'::jsonb;

alter table public.staff
  add column if not exists permissions_set boolean not null default false;

-- Touched when an admin saves permissions, so open shifts can refresh
-- without subscribing to the staff row (that row holds password hashes).
create table if not exists public.staff_permission_revisions (
  staff_id uuid primary key,
  updated_at timestamptz not null default now()
);

alter table public.staff_permission_revisions enable row level security;

do $$
begin
  if not exists (
    select 1
    from pg_policies
    where schemaname = 'public'
      and tablename = 'staff_permission_revisions'
      and policyname = 'staff_permission_revisions_select'
  ) then
    create policy staff_permission_revisions_select
      on public.staff_permission_revisions
      for select
      to authenticated
      using (
        public.is_admin()
        or staff_id in (
          select d.staff_id
          from public.device_staff_sessions d
          where d.auth_user_id = auth.uid()
        )
      );
  end if;
end $$;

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
    'can_manage_products',
    'can_manage_promotions',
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

-- Includes the new staff flags so older profile saves do not strip them.
create or replace function public.all_admin_permissions()
returns text[]
language sql
immutable
as $$
  select public.staff_permission_catalog();
$$;

create or replace function public.staff_member_permissions(p_staff_id uuid)
returns text[]
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  staff_role text;
  configured boolean := false;
  raw jsonb := '[]'::jsonb;
  keys text[] := '{}'::text[];
  linked uuid;
  staff_phone text;
  staff_username text;
  matched uuid;
begin
  if auth.uid() is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;

  select
    public._staff_normalize_role(s.role),
    coalesce(s.permissions_set, false),
    coalesce(s.permissions, '[]'::jsonb),
    s.profile_id,
    s.phone,
    s.username
  into staff_role, configured, raw, linked, staff_phone, staff_username
  from public.staff s
  where s.id = p_staff_id;

  if not found then
    return '{}'::text[];
  end if;

  -- Only an admin staff role receives every flag. A linked admin profile
  -- must not unlock switch/hold for a preparer, driver, or receptionist.
  if staff_role = 'admin' then
    return public.staff_permission_catalog();
  end if;

  if configured then
    if jsonb_typeof(raw) = 'array' then
      select coalesce(array_agg(distinct item), '{}'::text[])
        into keys
      from jsonb_array_elements_text(raw) as listed(item)
      where item = any (public.staff_permission_catalog());
    elsif jsonb_typeof(raw) = 'object' then
      select coalesce(array_agg(distinct e.key), '{}'::text[])
        into keys
      from jsonb_each_text(raw) as e
      where e.value in ('true', 't', '1')
        and e.key = any (public.staff_permission_catalog());
    end if;
    return coalesce(keys, '{}'::text[]);
  end if;

  select p.id
    into matched
  from public.profiles p
  left join auth.users u on u.id = p.id
  where p.id = linked
     or (
       staff_phone is not null
       and nullif(btrim(staff_phone), '') is not null
       and nullif(btrim(coalesce(p.phone, '')), '') = btrim(staff_phone)
     )
     or lower(coalesce(u.email, '')) = lower(btrim(coalesce(staff_username, '')))
     or lower(split_part(coalesce(u.email, ''), '@', 1))
          = lower(btrim(coalesce(staff_username, '')))
  order by case when p.id = linked then 0 else 1 end
  limit 1;

  if matched is null then
    return '{}'::text[];
  end if;

  return coalesce(
    (
      select array_agg(distinct item)
      from public.admin_permissions a
      cross join lateral unnest(coalesce(a.permissions, '{}'::text[])) as listed(item)
      where a.user_id = matched
        and item = any (public.staff_permission_catalog())
    ),
    '{}'::text[]
  );
end;
$$;

create or replace function public.admin_set_staff_permissions(
  p_staff_id uuid,
  p_permissions jsonb
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  cleaned jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;

  if not (
    public.is_admin()
    or exists (
      select 1
      from public.device_staff_sessions d
      where d.auth_user_id = auth.uid()
        and public._staff_normalize_role(d.staff_role) = 'admin'
    )
  ) then
    raise exception 'admin_required' using errcode = '42501';
  end if;

  if not exists (select 1 from public.staff s where s.id = p_staff_id) then
    raise exception 'staff_not_found' using errcode = '22023';
  end if;

  if jsonb_typeof(coalesce(p_permissions, '[]'::jsonb)) = 'array' then
    select coalesce(jsonb_agg(distinct to_jsonb(item)), '[]'::jsonb)
      into cleaned
    from jsonb_array_elements_text(p_permissions) as listed(item)
    where item = any (public.staff_permission_catalog());
  end if;

  update public.staff
  set
    permissions = coalesce(cleaned, '[]'::jsonb),
    permissions_set = true
  where id = p_staff_id;

  insert into public.staff_permission_revisions (staff_id, updated_at)
  values (p_staff_id, now())
  on conflict (staff_id) do update
  set updated_at = excluded.updated_at;
end;
$$;

grant execute on function public.staff_permission_catalog() to authenticated;
grant execute on function public.staff_member_permissions(uuid) to authenticated;
grant execute on function public.admin_set_staff_permissions(uuid, jsonb)
  to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1
       from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'public'
         and tablename = 'staff_permission_revisions'
     ) then
    alter publication supabase_realtime add table public.staff_permission_revisions;
  end if;
end $$;

notify pgrst, 'reload schema';
