-- Permanent closed Fujitsu POS invoice + comparison per order.
-- Safe additive only. No DROP / DELETE / TRUNCATE.

create table if not exists public.order_fujitsu_invoices (
  order_id uuid primary key references public.orders (id) on delete cascade,
  invoice_code text not null,
  closed_at timestamptz,
  customer_no bigint,
  salesdoc text,
  total numeric,
  paid numeric,
  totals jsonb not null default '{}'::jsonb,
  payments jsonb not null default '[]'::jsonb,
  items jsonb not null default '[]'::jsonb,
  receipt jsonb,
  -- 'matched' | 'has_diff' | 'unlinked'
  match_status text not null,
  mismatch_count integer not null default 0,
  -- {status, mismatch_count, missing_items, extra_items, qty_diffs, price_diffs}
  comparison jsonb not null default '{}'::jsonb,
  match_method text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists order_fujitsu_invoices_code_idx
  on public.order_fujitsu_invoices (invoice_code);
create index if not exists order_fujitsu_invoices_updated_idx
  on public.order_fujitsu_invoices (updated_at);

alter table public.order_fujitsu_invoices enable row level security;
grant select on public.order_fujitsu_invoices to authenticated;
grant all on public.order_fujitsu_invoices to service_role;

-- On-demand «سحب الفاتورة من السيستم» when the LAN hub is unreachable.
create table if not exists public.order_fujitsu_invoice_requests (
  order_id uuid primary key references public.orders (id) on delete cascade,
  -- 'pending' | 'linked' | 'not_found' | 'error'
  status text not null default 'pending',
  detail text,
  requested_at timestamptz not null default now(),
  handled_at timestamptz
);

create index if not exists order_fujitsu_invoice_requests_pending_idx
  on public.order_fujitsu_invoice_requests (requested_at)
  where status = 'pending';

alter table public.order_fujitsu_invoice_requests enable row level security;
grant select on public.order_fujitsu_invoice_requests to authenticated;
grant all on public.order_fujitsu_invoice_requests to service_role;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'order_fujitsu_invoices'
      and policyname = 'order_fujitsu_invoices_staff_select'
  ) then
    create policy "order_fujitsu_invoices_staff_select"
      on public.order_fujitsu_invoices
      for select to authenticated
      using (public.is_dashboard_staff() or public.is_warehouse());
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'order_fujitsu_invoice_requests'
      and policyname = 'order_fujitsu_invoice_requests_staff_select'
  ) then
    create policy "order_fujitsu_invoice_requests_staff_select"
      on public.order_fujitsu_invoice_requests
      for select to authenticated
      using (public.is_dashboard_staff() or public.is_warehouse());
  end if;
end
$$;

create or replace function public.request_order_fujitsu_invoice(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if not (public.is_dashboard_staff() or public.is_warehouse()) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  insert into public.order_fujitsu_invoice_requests (order_id, status, requested_at)
  values (p_order_id, 'pending', now())
  on conflict (order_id) do update
    set status = 'pending', detail = null, requested_at = now(), handled_at = null;
end;
$$;

revoke all on function public.request_order_fujitsu_invoice(uuid) from public, anon;
grant execute on function public.request_order_fujitsu_invoice(uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
