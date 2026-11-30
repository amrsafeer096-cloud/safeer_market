-- Persist the retail sal_invoices code claimed by cashier auto-complete
-- so one invoice can never complete two delivery orders.
-- Safe to re-run.

alter table public.orders
  add column if not exists fujitsu_invoice_code text;

comment on column public.orders.fujitsu_invoice_code is
  'Matched retail.dbo.sal_invoices code (e.g. 1/7/101/291126). '
  'Claimed once per order; never reused by cashier auto-complete.';

create unique index if not exists orders_fujitsu_invoice_code_uidx
  on public.orders (fujitsu_invoice_code)
  where fujitsu_invoice_code is not null
    and btrim(fujitsu_invoice_code) <> '';
