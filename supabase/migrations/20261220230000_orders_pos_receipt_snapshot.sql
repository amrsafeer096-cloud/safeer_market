-- «استخراج فاتورة السيستم»: the finalized Fujitsu cashier receipt, cached
-- once by the bridge (sync_orders_to_fujitsu.backfill_pos_receipt_snapshots)
-- so Cloud mode can show / print it without reaching the POS.
-- Additive only.

alter table public.orders
  add column if not exists pos_receipt_snapshot jsonb;

comment on column public.orders.pos_receipt_snapshot is
  'Finalized Fujitsu cashier receipt (header, lines, totals, payments) '
  'written once by the POS bridge after the invoice posts.';

notify pgrst, 'reload schema';
