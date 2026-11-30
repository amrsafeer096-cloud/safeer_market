-- Dashboard / phone-order query indexes after Fujitsu order backfill.
-- Speeds up: live order status (status + created_at), recent lists (created_at),
-- customer past orders (pos_customer_id / customer_phone + created_at), and
-- order_items lookups by order_id.

create index if not exists orders_created_at_desc_idx
  on public.orders (created_at desc);

create index if not exists orders_status_created_at_desc_idx
  on public.orders (status, created_at desc);

create index if not exists orders_pos_customer_id_created_at_desc_idx
  on public.orders (pos_customer_id, created_at desc);

create index if not exists orders_customer_phone_created_at_desc_idx
  on public.orders (customer_phone, created_at desc);

create index if not exists order_items_order_id_idx
  on public.order_items (order_id);
