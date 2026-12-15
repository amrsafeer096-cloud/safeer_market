-- Fix: permission denied for function staff_login on Staff Login screen.
-- Safe only: CREATE OR REPLACE (same return type) + GRANT EXECUTE.
-- No DROP / DELETE / TRUNCATE.

-- Keep the live return type (id, name, role, phone, username) so REPLACE
-- succeeds without DROP FUNCTION. profile_id / email remain available via
-- staff.profile_id when the device Auth session is present.
create or replace function public.staff_login(
  p_username text,
  p_password text
)
returns table (
  id uuid,
  name text,
  role text,
  phone text,
  username text
)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  row public.staff%rowtype;
  profile_disabled boolean := false;
begin
  -- Works for anon and authenticated. Device shift registration only when
  -- an Auth session exists (register_device_staff_session needs auth.uid()).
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
  end if;

  if auth.uid() is not null
     and to_regprocedure('public.register_device_staff_session(uuid)') is not null then
    begin
      perform public.register_device_staff_session(row.id);
    exception
      when undefined_function then
        null;
      when others then
        -- Login must still succeed if device-session bootstrap is unavailable.
        null;
    end;
  end if;

  id := row.id;
  name := row.name;
  role := public._staff_normalize_role(row.role);
  phone := row.phone;
  username := row.username;
  return next;
end;
$$;

grant execute on function public.staff_login(text, text) to anon, authenticated;

notify pgrst, 'reload schema';
