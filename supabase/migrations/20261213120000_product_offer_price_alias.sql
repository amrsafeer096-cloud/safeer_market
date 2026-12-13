-- Optional aliases for Fujitsu promo sync terminology.
-- Storefront continues to use discount_price; these mirror it for clarity.
alter table public.products
  add column if not exists offer_price numeric;

alter table public.products
  add column if not exists is_offer boolean not null default false;

comment on column public.products.offer_price is
  'Alias of active Fujitsu سعر الترويج (mirrors discount_price when set).';

comment on column public.products.is_offer is
  'True when an active Fujitsu promotion is mapped onto this product.';

notify pgrst, 'reload schema';
