-- Trigram indexes for ILIKE '%…%' search (reception customer / product /
-- order lookups outside the store). Additive only.

create extension if not exists pg_trgm with schema extensions;

-- pos_customers (reception customer search: name / phones / street)
create index if not exists pos_customers_full_name_trgm_idx
  on public.pos_customers using gin (full_name extensions.gin_trgm_ops);
create index if not exists pos_customers_phone_trgm_idx
  on public.pos_customers using gin (phone extensions.gin_trgm_ops);
create index if not exists pos_customers_phone2_trgm_idx
  on public.pos_customers using gin (phone2 extensions.gin_trgm_ops);
create index if not exists pos_customers_address_trgm_idx
  on public.pos_customers using gin (address extensions.gin_trgm_ops);
create index if not exists pos_customers_street_trgm_idx
  on public.pos_customers using gin (street extensions.gin_trgm_ops);

-- profiles (app customers)
create index if not exists profiles_full_name_trgm_idx
  on public.profiles using gin (full_name extensions.gin_trgm_ops);
create index if not exists profiles_phone_trgm_idx
  on public.profiles using gin (phone extensions.gin_trgm_ops);

-- orders (invoice / order search)
create index if not exists orders_customer_name_trgm_idx
  on public.orders using gin (customer_name extensions.gin_trgm_ops);
create index if not exists orders_customer_phone_trgm_idx
  on public.orders using gin (customer_phone extensions.gin_trgm_ops);
create index if not exists orders_address_details_trgm_idx
  on public.orders using gin (address_details extensions.gin_trgm_ops);
create index if not exists orders_pos_receipt_number_trgm_idx
  on public.orders using gin (pos_receipt_number extensions.gin_trgm_ops);

-- products (name / barcode contains)
create index if not exists products_name_trgm_idx
  on public.products using gin (name extensions.gin_trgm_ops);
create index if not exists products_barcode_trgm_idx
  on public.products using gin (barcode extensions.gin_trgm_ops);

notify pgrst, 'reload schema';
