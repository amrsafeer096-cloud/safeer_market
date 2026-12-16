-- Latest supplier unit cost mirrored from Fujitsu goods receipts.
-- Additive only: no drop, delete, or truncate.

alter table public.products
  add column if not exists last_cost numeric;

comment on column public.products.last_cost is
  'آخر سعر تكلفة: newest Fujitsu GRN (doctype 2010) stk_order_items.costprice, else sys_item_units.costprice.';

notify pgrst, 'reload schema';
