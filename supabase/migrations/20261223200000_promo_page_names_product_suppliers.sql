-- ترويج صنف: page names + supplier («المورد») filter.
-- Additive only: ADD COLUMN IF NOT EXISTS, CREATE INDEX IF NOT EXISTS,
-- CREATE OR REPLACE FUNCTION, GRANT EXECUTE. No DROP / DELETE / TRUNCATE.

-- ---------- Page names («صفحة 1 • حلواني») ----------
alter table public.promo_programs
  add column if not exists page_names jsonb not null default '{}'::jsonb;

comment on column public.promo_programs.page_names is
  'Page names keyed by page number text: {"1": "حلواني"}; separate from page_notes.';

-- ---------- Product suppliers ----------
-- Fujitsu sys_item_suppliers (status = 1) per ItemEan, filled by sync_direct.py.
-- Numbers match public.app_suppliers.id (= sys_supplier.supplierno).
alter table public.products
  add column if not exists supplier_nos integer[];

comment on column public.products.supplier_nos is
  'Fujitsu supplier numbers (sys_item_suppliers, status 1) for this item.';

create index if not exists products_supplier_nos_gin
  on public.products using gin (supplier_nos);

-- Supplier picker for «بحث الأصناف»: only suppliers that have products.
-- app_suppliers is readable by warehouse/admin only, so this is the
-- promotions-staff path.
create or replace function public.promo_supplier_options()
returns table (supplier_no integer, name text, product_count integer)
language sql
stable
security definer
set search_path = public
as $$
  select
    u.no::integer as supplier_no,
    coalesce(nullif(btrim(s.name), ''), 'مورد #' || u.no) as name,
    count(*)::integer as product_count
  from public.products p
  cross join lateral unnest(p.supplier_nos) as u(no)
  left join public.app_suppliers s on s.id = u.no
  where public.can_manage_promo_programs()
  group by u.no, s.name
  order by 2;
$$;

revoke all on function public.promo_supplier_options() from public;
grant execute on function public.promo_supplier_options() to authenticated;

notify pgrst, 'reload schema';
