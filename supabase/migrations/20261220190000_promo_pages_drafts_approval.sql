-- ترويج صنف: multi-page programs, resumable drafts, and a separate
-- «اعتماد وتنشيط الترويج» grant (can_approve_promotions).
-- Additive only: ADD COLUMN IF NOT EXISTS, CREATE OR REPLACE FUNCTION and
-- new policies guarded by pg_policies. No DROP / DELETE / TRUNCATE.

-- ---------- Columns ----------
alter table public.promo_program_items
  add column if not exists page_number integer not null default 1;

alter table public.promo_programs
  add column if not exists page_notes jsonb not null default '{}'::jsonb;

alter table public.promo_programs
  add column if not exists page_count integer not null default 1;

-- Full editor state of a draft (pages, every line incl. unfinished prices,
-- below-cost acknowledgements). Item rows are written only on approval,
-- so a draft never has to satisfy the item price checks.
alter table public.promo_programs
  add column if not exists draft_payload jsonb;

comment on column public.promo_program_items.page_number is
  'Program page (صفحة 1, 2, …) — mapped 1:1 onto magazine pages.';
comment on column public.promo_programs.page_notes is
  'Designer notes per page, keyed by page number text: {"1": "..."}';
comment on column public.promo_programs.draft_payload is
  'Editor snapshot of a draft; never read by the Fujitsu bridge.';

-- ---------- Permission catalog: + can_approve_promotions ----------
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
    'can_approve_promotions',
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

-- ---------- Who may manage / approve programs ----------
-- With a staff shift on this device the shift decides (admin role, or the
-- saved flag); without one, the signed-in account must be an admin.
create or replace function public.promo_shift_allows(p_key text)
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

  if found then
    if shift_role = 'admin' then
      return true;
    end if;
    return p_key = any (public.staff_member_permissions(shift_staff));
  end if;

  return public.is_admin();
end;
$$;

create or replace function public.can_manage_promo_programs()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.is_admin()
      or public.promo_shift_allows('can_manage_promotions');
$$;

create or replace function public.can_approve_promo_programs()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.promo_shift_allows('can_approve_promotions');
$$;

grant execute on function public.promo_shift_allows(text) to authenticated;
grant execute on function public.can_manage_promo_programs() to authenticated;
grant execute on function public.can_approve_promo_programs() to authenticated;

-- ---------- RLS: staff with can_manage_promotions (additive) ----------
do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'promo_programs'
      and policyname = 'promo_programs_staff_manage'
  ) then
    create policy promo_programs_staff_manage
      on public.promo_programs
      for all
      to authenticated
      using (public.can_manage_promo_programs())
      with check (public.can_manage_promo_programs());
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'promo_program_items'
      and policyname = 'promo_program_items_staff_manage'
  ) then
    create policy promo_program_items_staff_manage
      on public.promo_program_items
      for all
      to authenticated
      using (public.can_manage_promo_programs())
      with check (public.can_manage_promo_programs());
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'fujitsu_promo_queue'
      and policyname = 'fujitsu_promo_queue_staff_select'
  ) then
    create policy fujitsu_promo_queue_staff_select
      on public.fujitsu_promo_queue
      for select
      to authenticated
      using (public.can_manage_promo_programs());
  end if;
end $$;

-- ---------- Queue: drafts never reach Fujitsu; approve is gated ----------
-- 'create' (write as غير مستخدم) is no longer queued: a program is written to
-- Fujitsu only by 'approve', which needs can_approve_promotions. The
-- permission error is raised outside the catch-all so it reaches the app.
create or replace function public.enqueue_fujitsu_promo(
  p_program_id uuid,
  p_action text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_program_id is null or p_action is null or btrim(p_action) = '' then
    return;
  end if;

  if p_action = 'create' then
    return;
  end if;

  if p_action = 'approve' and not public.can_approve_promo_programs() then
    raise exception
      'اعتماد وتنشيط الترويج متاح للمديرين أو من لديه الصلاحية فقط'
      using errcode = '42501';
  end if;

  if not exists (
    select 1 from public.promo_program_items i
    where i.program_id = p_program_id
  ) then
    raise exception 'لا يمكن اعتماد برنامج بدون أصناف' using errcode = '22023';
  end if;

  begin
    if exists (
      select 1
      from public.fujitsu_promo_queue q
      where q.program_id = p_program_id
        and q.action = p_action
        and q.status = 'pending'
    ) then
      return;
    end if;

    insert into public.fujitsu_promo_queue (program_id, action)
    values (p_program_id, p_action);

    update public.promo_programs
    set status = 'pending_fujitsu',
        updated_at = timezone('utc', now()),
        last_error = null
    where id = p_program_id;
  exception
    when others then
      raise warning 'enqueue_fujitsu_promo(%) failed: %', p_action, sqlerrm;
  end;
end;
$$;

grant execute on function public.enqueue_fujitsu_promo(uuid, text) to authenticated;
grant execute on function public.enqueue_fujitsu_promo(uuid, text) to service_role;

notify pgrst, 'reload schema';
