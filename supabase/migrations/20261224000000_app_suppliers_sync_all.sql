-- «المورد»: every Fujitsu supplier, including ones added today.
-- Additive only: CREATE INDEX IF NOT EXISTS, ADD COLUMN IF NOT EXISTS,
-- CREATE OR REPLACE FUNCTION, GRANT EXECUTE. No DROP / DELETE / TRUNCATE.

-- The live table is (id = sys_supplier.supplierno, name) with no key, so
-- sync_direct.py / grn_sync could not upsert into it and new suppliers
-- never arrived. Checked before writing: 551 rows, 551 distinct ids, no nulls.
create unique index if not exists app_suppliers_id_key
  on public.app_suppliers (id);

alter table public.app_suppliers
  add column if not exists updated_at timestamptz not null default now();

-- Picker list: every supplier (item count 0 when it has no products yet),
-- plus numbers seen on products but missing from app_suppliers.
-- Ordered by supplier number; the app ranks search results itself.
create or replace function public.promo_supplier_options()
returns table (supplier_no integer, name text, product_count integer)
language sql
stable
security definer
set search_path = public
as $$
  with counts as (
    select u.no::integer as no, count(*)::integer as n
    from public.products p
    cross join lateral unnest(p.supplier_nos) as u(no)
    group by u.no
  ),
  numbers as (
    select s.id::integer as no from public.app_suppliers s
    union
    select c.no from counts c
  )
  select
    x.no as supplier_no,
    coalesce(nullif(btrim(s.name), ''), 'مورد #' || x.no) as name,
    coalesce(c.n, 0) as product_count
  from numbers x
  left join public.app_suppliers s on s.id = x.no
  left join counts c on c.no = x.no
  where public.can_manage_promo_programs()
  order by x.no;
$$;

revoke all on function public.promo_supplier_options() from public;
grant execute on function public.promo_supplier_options() to authenticated;

notify pgrst, 'reload schema';
