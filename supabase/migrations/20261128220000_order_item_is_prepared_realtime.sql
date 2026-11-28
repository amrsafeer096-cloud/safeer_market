-- Live preparer checkmarks: persist is_prepared on order_items and
-- broadcast order_items over Realtime so Admin/Taker screens update live.
-- Safe to re-run.

alter table public.order_items
  add column if not exists is_prepared boolean not null default false;

comment on column public.order_items.is_prepared is
  'True when the preparer has checked off this line during preparation.';

create index if not exists order_items_order_prepared_idx
  on public.order_items (order_id, is_prepared);

-- Realtime for item toggles / adds / removes / substitutes.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'order_items'
  ) then
    alter publication supabase_realtime add table public.order_items;
  end if;
end;
$$;

alter table public.order_items replica identity full;

-- Staff may read every order line (Admin / Taker / Warehouse).
drop policy if exists "order_items_staff_select" on public.order_items;
create policy "order_items_staff_select"
  on public.order_items
  for select
  to authenticated
  using (
    public.is_admin()
    or public.is_warehouse()
    or public.is_order_taker()
  );

-- Toggle only the prep checkbox while the parent order is still editable.
drop policy if exists "order_items_prep_check_update" on public.order_items;
create policy "order_items_prep_check_update"
  on public.order_items
  for update
  to authenticated
  using (
    (public.is_admin() or public.is_warehouse() or public.is_order_taker())
    and exists (
      select 1
      from public.orders o
      where o.id = order_items.order_id
        and public.order_status_allows_live_edit(o.status)
        and o.prep_completed_at is null
    )
  )
  with check (
    (public.is_admin() or public.is_warehouse() or public.is_order_taker())
    and exists (
      select 1
      from public.orders o
      where o.id = order_items.order_id
        and public.order_status_allows_live_edit(o.status)
        and o.prep_completed_at is null
    )
  );

-- Security-definer RPC so preparers (warehouse) can flip the flag reliably.
create or replace function public.set_order_item_prepared(
  p_item_id uuid,
  p_prepared boolean
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_order_id uuid;
  v_status text;
  v_prep timestamptz;
begin
  if auth.uid() is null then
    raise exception 'Not signed in' using errcode = '28000';
  end if;

  if not (
    public.is_admin()
    or public.is_warehouse()
    or public.is_order_taker()
  ) then
    raise exception 'Not allowed' using errcode = '42501';
  end if;

  select oi.order_id, o.status, o.prep_completed_at
    into v_order_id, v_status, v_prep
  from public.order_items oi
  join public.orders o on o.id = oi.order_id
  where oi.id = p_item_id;

  if v_order_id is null then
    raise exception 'Item not found' using errcode = 'P0002';
  end if;

  if v_prep is not null
     or not public.order_status_allows_live_edit(v_status) then
    raise exception 'Order not in preparation' using errcode = 'P0001';
  end if;

  update public.order_items
  set is_prepared = coalesce(p_prepared, false)
  where id = p_item_id;
end;
$$;

revoke all on function public.set_order_item_prepared(uuid, boolean)
  from public, anon;
grant execute on function public.set_order_item_prepared(uuid, boolean)
  to authenticated;
