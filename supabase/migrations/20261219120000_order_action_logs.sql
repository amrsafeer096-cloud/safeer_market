-- Attribution for «تغيير المحضر» / «تبديل الأوردر» + per-order action log.
-- Safe additive only: ADD COLUMN IF NOT EXISTS / CREATE ... IF NOT EXISTS.
-- No DROP / DELETE / TRUNCATE.

alter table public.orders
  add column if not exists last_preparer_changed_by text,
  add column if not exists last_preparer_changed_at timestamptz,
  add column if not exists last_preparer_from text,
  add column if not exists last_switched_by text,
  add column if not exists last_switched_at timestamptz;

create table if not exists public.order_action_logs (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null,
  -- 'change_preparer' | 'switch_order' | 'hold_order' | 'resume_order'
  action_type text not null,
  actor_name text not null,
  actor_role text,
  actor_staff_id text,
  previous_value text,
  new_value text,
  reason text,
  created_at timestamptz not null default now()
);

create index if not exists order_action_logs_order_id_idx
  on public.order_action_logs (order_id, created_at desc);

alter table public.order_action_logs enable row level security;

grant select, insert on public.order_action_logs to authenticated;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'order_action_logs'
      and policyname = 'order_action_logs_staff_select'
  ) then
    create policy "order_action_logs_staff_select"
      on public.order_action_logs
      for select to authenticated
      using (public.is_dashboard_staff() or public.is_warehouse());
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'order_action_logs'
      and policyname = 'order_action_logs_staff_insert'
  ) then
    create policy "order_action_logs_staff_insert"
      on public.order_action_logs
      for insert to authenticated
      with check (
        (public.is_dashboard_staff() or public.is_warehouse())
        and length(trim(actor_name)) > 0
      );
  end if;
end
$$;

-- Live manager alerts when a preparer changes / switches an order.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'public'
         and tablename = 'order_action_logs'
     ) then
    alter publication supabase_realtime add table public.order_action_logs;
  end if;
end
$$;

notify pgrst, 'reload schema';
