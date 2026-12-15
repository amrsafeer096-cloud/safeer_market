-- Unify device Auth identity with the active staff shift actor.
-- Safe additive schema only (no DROP/DELETE/TRUNCATE of data tables).

-- ---------- Columns for attribution ----------
alter table public.orders
  add column if not exists taker_staff_id uuid references public.staff (id)
    on delete set null;

alter table public.orders
  add column if not exists preparer_id uuid references public.profiles (id)
    on delete set null;

create index if not exists orders_taker_staff_id_idx
  on public.orders (taker_staff_id)
  where taker_staff_id is not null;

create index if not exists orders_preparer_id_idx
  on public.orders (preparer_id)
  where preparer_id is not null;

-- ---------- Per-device active staff shift ----------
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

-- ---------- RPCs ----------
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

create or replace function public.current_device_staff()
returns table (
  staff_id uuid,
  staff_name text,
  staff_role text,
  staff_username text,
  profile_id uuid
)
language sql
stable
security definer
set search_path = public
as $$
  select
    d.staff_id,
    d.staff_name,
    d.staff_role,
    d.staff_username,
    d.profile_id
  from public.device_staff_sessions d
  where d.auth_user_id = auth.uid()
  limit 1;
$$;

-- Link / clear staff.profile_id by email (admin).
create or replace function public.admin_link_staff_profile(
  p_staff_id uuid,
  p_email text default null,
  p_clear boolean default false
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid;
  email_norm text;
begin
  if not public.has_permission('manage_users')
     and not public.has_permission('manage_preparers')
     and not public.has_permission('manage_drivers')
     and not public.is_admin() then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  if p_clear then
    update public.staff set profile_id = null where id = p_staff_id;
    return;
  end if;

  email_norm := lower(btrim(coalesce(p_email, '')));
  if email_norm = '' or position('@' in email_norm) = 0 then
    raise exception 'invalid_email' using errcode = '22023';
  end if;

  select u.id into uid
  from auth.users u
  where lower(u.email) = email_norm
  limit 1;

  if uid is null then
    raise exception 'email_not_found' using errcode = '22023';
  end if;

  -- Ensure a profiles row exists for the auth user.
  insert into public.profiles (id)
  values (uid)
  on conflict (id) do nothing;

  update public.staff
  set profile_id = uid
  where id = p_staff_id;
end;
$$;

-- Expand staff_login result with linked profile/email.
drop function if exists public.staff_login(text, text);

create or replace function public.staff_login(
  p_username text,
  p_password text
)
returns table (
  id uuid,
  name text,
  role text,
  phone text,
  username text,
  profile_id uuid,
  email text
)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  row public.staff%rowtype;
  profile_disabled boolean := false;
  linked_email text;
begin
  if auth.uid() is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  if btrim(coalesce(p_username, '')) = '' or coalesce(p_password, '') = '' then
    raise exception 'invalid_credentials' using errcode = '22023';
  end if;

  select * into row
  from public.staff s
  where lower(s.username) = lower(btrim(p_username))
  limit 1;

  if not found
     or not public._staff_password_matches(p_password, row.password_hash) then
    raise exception 'invalid_credentials' using errcode = '22023';
  end if;

  if not coalesce(row.is_active, true) then
    raise exception 'account_disabled' using errcode = '42501';
  end if;

  if row.profile_id is not null then
    select coalesce(p.staff_disabled, false) into profile_disabled
    from public.profiles p
    where p.id = row.profile_id;
    if coalesce(profile_disabled, false) then
      raise exception 'account_disabled' using errcode = '42501';
    end if;

    select u.email::text into linked_email
    from auth.users u
    where u.id = row.profile_id;
  end if;

  -- Register this device's active shift actor immediately.
  perform public.register_device_staff_session(row.id);

  id := row.id;
  name := row.name;
  role := public._staff_normalize_role(row.role);
  phone := row.phone;
  username := row.username;
  profile_id := row.profile_id;
  email := linked_email;
  return next;
end;
$$;

-- Overwrite phone/external order taker from the active staff shift.
create or replace function public.orders_apply_active_staff_taker()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  s_name text;
  s_id uuid;
begin
  if TG_OP = 'INSERT'
     and coalesce(NEW.order_source, '') in ('phone', 'external') then
    select d.staff_name, d.staff_id
      into s_name, s_id
    from public.device_staff_sessions d
    where d.auth_user_id = auth.uid()
    limit 1;

    if s_name is not null and btrim(s_name) <> '' then
      NEW.taker_name := btrim(s_name);
      NEW.taker_staff_id := s_id;
    end if;
  end if;
  return NEW;
end;
$$;

drop trigger if exists trg_orders_apply_active_staff_taker on public.orders;
create trigger trg_orders_apply_active_staff_taker
  before insert on public.orders
  for each row
  execute function public.orders_apply_active_staff_taker();

revoke all on function public.register_device_staff_session(uuid) from public, anon;
revoke all on function public.clear_device_staff_session() from public, anon;
revoke all on function public.current_device_staff() from public, anon;
revoke all on function public.admin_link_staff_profile(uuid, text, boolean)
  from public, anon;
revoke all on function public.staff_login(text, text) from public, anon;

grant execute on function public.register_device_staff_session(uuid) to authenticated;
grant execute on function public.clear_device_staff_session() to authenticated;
grant execute on function public.current_device_staff() to authenticated;
grant execute on function public.admin_link_staff_profile(uuid, text, boolean)
  to authenticated;
grant execute on function public.staff_login(text, text) to authenticated;
