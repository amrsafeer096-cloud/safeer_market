-- «سجل حركات الطلب»: item-change audit trail + preparer history on cancel.
-- Safe additive only. No DROP / DELETE / TRUNCATE.

create table if not exists public.order_activity_logs (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null,
  -- item_added | item_cancelled | item_substituted | substitute_proposed
  -- | substitute_rejected | qty_updated
  action_type text not null,
  item_name text,
  details text,
  actor_name text not null,
  actor_role text,
  created_at timestamptz not null default now()
);

create index if not exists order_activity_logs_order_id_idx
  on public.order_activity_logs (order_id, created_at);
create index if not exists order_activity_logs_created_idx
  on public.order_activity_logs (created_at);

alter table public.order_activity_logs enable row level security;
grant select, insert on public.order_activity_logs to authenticated;
grant all on public.order_activity_logs to service_role;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'order_activity_logs'
      and policyname = 'order_activity_logs_staff_select'
  ) then
    create policy "order_activity_logs_staff_select"
      on public.order_activity_logs
      for select to authenticated
      using (public.is_dashboard_staff() or public.is_warehouse());
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'order_activity_logs'
      and policyname = 'order_activity_logs_staff_insert'
  ) then
    create policy "order_activity_logs_staff_insert"
      on public.order_activity_logs
      for insert to authenticated
      with check (
        (public.is_dashboard_staff() or public.is_warehouse())
        and length(trim(actor_name)) > 0
      );
  end if;
end
$$;

-- Cancelling clears preparer_name; keep who was preparing for «طلباتي».
alter table public.orders
  add column if not exists cancelled_preparer_name text;

create or replace function public.orders_keep_cancelled_preparer()
returns trigger
language plpgsql
set search_path to 'public'
as $$
begin
  if lower(coalesce(new.status, '')) in ('cancelled', 'canceled')
     and nullif(btrim(coalesce(new.preparer_name, '')), '') is null
     and nullif(btrim(coalesce(old.preparer_name, '')), '') is not null then
    new.cancelled_preparer_name := btrim(old.preparer_name);
  end if;
  return new;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_trigger
    where tgname = 'orders_keep_cancelled_preparer'
      and tgrelid = 'public.orders'::regclass
  ) then
    create trigger orders_keep_cancelled_preparer
      before update of status, preparer_name on public.orders
      for each row execute function public.orders_keep_cancelled_preparer();
  end if;
end
$$;

create index if not exists orders_preparer_name_created_idx
  on public.orders (preparer_name, created_at desc);
create index if not exists orders_cancelled_preparer_idx
  on public.orders (cancelled_preparer_name)
  where cancelled_preparer_name is not null;

notify pgrst, 'reload schema';
