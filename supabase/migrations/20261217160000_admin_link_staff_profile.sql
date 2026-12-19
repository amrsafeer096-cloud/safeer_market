-- Link a staff row to an existing storefront account, or clear that link.
-- Additive only: new columns, CREATE OR REPLACE, GRANT, UPDATE of the new
-- email column. No DROP, DELETE, or TRUNCATE.

alter table public.staff
  add column if not exists linked_email text;

comment on column public.staff.linked_email is
  'Lowercased Auth email linked to this staff login. Null means username-only.';

alter table public.profiles
  add column if not exists role_managed_by_staff boolean not null default false;

comment on column public.profiles.role_managed_by_staff is
  'True only when admin_link_staff_profile raised a customer role for a staff link. Existing admin roles stay false.';

-- Fill the display email for links that already exist. Does not change
-- profile_id, role, or is_active.
update public.staff s
set linked_email = lower(u.email::text)
from auth.users u
where s.profile_id = u.id
  and u.email is not null
  and btrim(u.email::text) <> ''
  and (s.linked_email is null or btrim(s.linked_email) = '');

create or replace function public.admin_link_staff_profile(
  p_staff_id uuid,
  p_email text default null,
  p_clear boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  staff_role text;
  old_profile uuid;
  email_norm text;
  uid uuid;
  current_role text;
  managed boolean := false;
  mapped text;
  device_role text;
  allowed boolean := false;
  found_row boolean := false;
begin
  select public._staff_normalize_role(s.role), s.profile_id
    into staff_role, old_profile
  from public.staff s
  where s.id = p_staff_id;
  found_row := found;

  if public.is_admin() or public.has_permission('manage_users') then
    allowed := true;
  elsif staff_role = 'preparer'
        and public.has_permission('manage_preparers') then
    allowed := true;
  elsif staff_role = 'driver'
        and public.has_permission('manage_drivers') then
    allowed := true;
  end if;

  if not allowed
     and auth.uid() is not null
     and to_regclass('public.device_staff_sessions') is not null then
    select public._staff_normalize_role(d.staff_role)
      into device_role
    from public.device_staff_sessions d
    where d.auth_user_id = auth.uid()
    limit 1;
    if device_role = 'admin' then
      allowed := true;
    end if;
  end if;

  if not allowed then
    return jsonb_build_object('ok', false, 'reason', 'forbidden');
  end if;

  if not found_row then
    return jsonb_build_object('ok', false, 'reason', 'staff_not_found');
  end if;

  if coalesce(p_clear, false) then
    update public.staff
    set profile_id = null,
        linked_email = null
    where id = p_staff_id;

    if old_profile is not null
       and not exists (
         select 1
         from public.staff s
         where s.profile_id = old_profile
           and s.id <> p_staff_id
           and coalesce(s.is_active, true)
       ) then
      select coalesce(p.role_managed_by_staff, false)
        into managed
      from public.profiles p
      where p.id = old_profile;

      if coalesce(managed, false) then
        perform set_config('app.role_change_allowed', 'on', true);
        update public.profiles
        set role = 'customer',
            role_managed_by_staff = false
        where id = old_profile
          and coalesce(role_managed_by_staff, false);
        perform set_config('app.role_change_allowed', 'off', true);
      end if;
    end if;

    return jsonb_build_object('ok', true, 'cleared', true);
  end if;

  email_norm := lower(btrim(coalesce(p_email, '')));
  if email_norm = '' or position('@' in email_norm) = 0 then
    return jsonb_build_object('ok', false, 'reason', 'invalid_email');
  end if;

  select u.id
    into uid
  from auth.users u
  where lower(u.email) = email_norm
  limit 1;

  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'email_not_found');
  end if;

  insert into public.profiles (id)
  values (uid)
  on conflict (id) do nothing;

  update public.staff
  set profile_id = uid,
      linked_email = email_norm
  where id = p_staff_id;

  mapped := case staff_role
    when 'admin' then 'admin'
    when 'preparer' then 'warehouse'
    when 'driver' then 'driver'
    else null
  end;

  if mapped is not null then
    select p.role, coalesce(p.role_managed_by_staff, false)
      into current_role, managed
    from public.profiles p
    where p.id = uid;

    if current_role is null
       or current_role = 'customer'
       or coalesce(managed, false) then
      perform set_config('app.role_change_allowed', 'on', true);
      update public.profiles
      set role = mapped,
          role_managed_by_staff = true
      where id = uid
        and (
          role is null
          or role = 'customer'
          or coalesce(role_managed_by_staff, false)
        );
      perform set_config('app.role_change_allowed', 'off', true);
    end if;
  end if;

  return jsonb_build_object(
    'ok', true,
    'linked', true,
    'profile_id', uid,
    'email', email_norm,
    'role', staff_role
  );
end;
$$;

revoke all on function public.admin_link_staff_profile(uuid, text, boolean)
  from public;
grant execute on function public.admin_link_staff_profile(uuid, text, boolean)
  to anon, authenticated;

notify pgrst, 'reload schema';
