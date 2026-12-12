-- Offer validity window on products (admin magazine + storefront offers).
alter table public.products
  add column if not exists offer_start_date timestamptz;

alter table public.products
  add column if not exists offer_end_date timestamptz;

comment on column public.products.offer_start_date is
  'When discount_price becomes active (null = already active).';

comment on column public.products.offer_end_date is
  'When discount_price expires (null = until stock / manual clear).';

create index if not exists products_offer_window_idx
  on public.products (offer_start_date, offer_end_date)
  where discount_price is not null and discount_price > 0;

-- Lightweight key/value settings (default promo period for magazine generator).
create table if not exists public.app_settings (
  key text primary key,
  value jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default timezone('utc', now())
);

comment on table public.app_settings is
  'Global app/admin settings (e.g. default_offer_period).';

insert into public.app_settings (key, value)
values (
  'default_offer_period',
  jsonb_build_object(
    'until_stock', true,
    'start', null,
    'end', null
  )
)
on conflict (key) do nothing;

alter table public.app_settings enable row level security;

drop policy if exists app_settings_select_authenticated on public.app_settings;
create policy app_settings_select_authenticated
  on public.app_settings
  for select
  to authenticated
  using (true);

drop policy if exists app_settings_write_admin on public.app_settings;
create policy app_settings_write_admin
  on public.app_settings
  for all
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

notify pgrst, 'reload schema';
