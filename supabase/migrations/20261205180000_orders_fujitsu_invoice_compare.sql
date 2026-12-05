-- Snapshot of the Fujitsu cashier invoice for admin «مقارنة الطلب بالسيستم».

alter table public.orders
  add column if not exists fujitsu_invoice_items jsonb,
  add column if not exists fujitsu_invoice_total numeric,
  add column if not exists invoice_has_mismatch boolean not null default false,
  add column if not exists invoice_mismatch_count integer not null default 0;

comment on column public.orders.fujitsu_invoice_items is
  'Exact line-item snapshot from retail.dbo.sal_invoices_items '
  '(barcode, item_code, name, qty, unit, pieces, is_weight, unit_price, line_total).';

comment on column public.orders.fujitsu_invoice_total is
  'Net totalvalue from the matched retail.dbo.sal_invoices row.';

comment on column public.orders.invoice_has_mismatch is
  'True when any ordered line is missing / qty-weight differs / invoice has extras.';

comment on column public.orders.invoice_mismatch_count is
  'Count of mismatched / missing / extra lines vs the Fujitsu invoice snapshot.';

create index if not exists orders_invoice_has_mismatch_idx
  on public.orders (invoice_has_mismatch)
  where invoice_has_mismatch = true;

notify pgrst, 'reload schema';
