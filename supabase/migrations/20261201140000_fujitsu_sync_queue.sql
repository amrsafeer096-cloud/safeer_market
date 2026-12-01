-- Unified Fujitsu sync queue: every dashboard/app change becomes one ordered job.
-- Bridge writes from sync_orders_to_fujitsu.py set updated_by_fujitsu = true so
-- triggers do not re-enqueue (anti infinite-loop).

-- ---------------------------------------------------------------------------
-- 1) Flag column on orders (consumed by BEFORE trigger)
-- ---------------------------------------------------------------------------
alter table public.orders
  add column if not exists updated_by_fujitsu boolean not null default false;

comment on column public.orders.updated_by_fujitsu is
  'Set true by the Fujitsu bridge before writing watermarks / reverse-sync. '
  'BEFORE trigger clears it and skips enqueue.';

-- ---------------------------------------------------------------------------
-- 2) Queue table
-- ---------------------------------------------------------------------------
create table if not exists public.fujitsu_sync_queue (
  id bigserial primary key,
  order_id uuid not null references public.orders (id) on delete cascade,
  action text not null
    check (action in (
      'create',
      'update_items',
      'update_header',
      'update_status',
      'assign_preparer',
      'assign_driver',
      'cancel'
    )),
  status text not null default 'pending'
    check (status in ('pending', 'processing', 'done', 'failed')),
  attempts int not null default 0,
  last_error text,
  created_at timestamptz not null default timezone('utc', now()),
  processed_at timestamptz
);

create index if not exists fujitsu_sync_queue_pending_id_idx
  on public.fujitsu_sync_queue (id asc)
  where status = 'pending';

create index if not exists fujitsu_sync_queue_order_action_pending_idx
  on public.fujitsu_sync_queue (order_id, action)
  where status = 'pending';

create index if not exists fujitsu_sync_queue_order_id_idx
  on public.fujitsu_sync_queue (order_id);

comment on table public.fujitsu_sync_queue is
  'Ordered App→Fujitsu work items. Consumed by sync_orders_to_fujitsu.py.';

alter table public.fujitsu_sync_queue enable row level security;

-- Service role / authenticated staff may read; only service role writes via bridge.
drop policy if exists fujitsu_sync_queue_select_staff on public.fujitsu_sync_queue;
create policy fujitsu_sync_queue_select_staff
  on public.fujitsu_sync_queue
  for select
  to authenticated
  using (public.is_admin() or public.is_order_taker());

grant select on public.fujitsu_sync_queue to authenticated;
grant all on public.fujitsu_sync_queue to service_role;
grant usage, select on sequence public.fujitsu_sync_queue_id_seq to service_role;

-- ---------------------------------------------------------------------------
-- 3) Enqueue helper (dedupe pending same order_id + action)
-- ---------------------------------------------------------------------------
create or replace function public.enqueue_fujitsu_sync(
  p_order_id uuid,
  p_action text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_order_id is null or p_action is null or btrim(p_action) = '' then
    return;
  end if;

  if exists (
    select 1
    from public.fujitsu_sync_queue q
    where q.order_id = p_order_id
      and q.action = p_action
      and q.status = 'pending'
  ) then
    return;
  end if;

  insert into public.fujitsu_sync_queue (order_id, action)
  values (p_order_id, p_action);
exception
  when others then
    -- Never block the originating DML on queue issues.
    raise warning 'enqueue_fujitsu_sync(%) failed: %', p_action, sqlerrm;
end;
$$;

revoke all on function public.enqueue_fujitsu_sync(uuid, text) from public, anon;
grant execute on function public.enqueue_fujitsu_sync(uuid, text) to authenticated;
grant execute on function public.enqueue_fujitsu_sync(uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 4) Orders INSERT → create
-- ---------------------------------------------------------------------------
create or replace function public.trg_orders_fujitsu_queue_insert()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  -- Bridge-originated inserts (rare) skip the queue.
  if coalesce(new.updated_by_fujitsu, false) then
    return new;
  end if;
  perform public.enqueue_fujitsu_sync(new.id, 'create');
  return new;
end;
$$;

drop trigger if exists orders_fujitsu_queue_insert on public.orders;
create trigger orders_fujitsu_queue_insert
  after insert on public.orders
  for each row
  execute function public.trg_orders_fujitsu_queue_insert();

-- ---------------------------------------------------------------------------
-- 5) Orders UPDATE → enqueue by changed fields (skip bridge / watermark-only)
-- ---------------------------------------------------------------------------
create or replace function public.trg_orders_fujitsu_queue_update()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  only_bridge boolean;
begin
  -- Bridge write: consume flag and never enqueue.
  if coalesce(new.updated_by_fujitsu, false) then
    new.updated_by_fujitsu := false;
    return new;
  end if;

  -- Watermark / KPI-only patches from the bridge (without the flag) — ignore.
  only_bridge :=
       new.status is not distinct from old.status
   and new.preparer_name is not distinct from old.preparer_name
   and new.driver_name is not distinct from old.driver_name
   and new.customer_name is not distinct from old.customer_name
   and new.customer_phone is not distinct from old.customer_phone
   and new.address_details is not distinct from old.address_details
   and new.delivery_fee is not distinct from old.delivery_fee
   and new.payment_method is not distinct from old.payment_method
   and new.total_amount is not distinct from old.total_amount
   and new.is_being_edited is not distinct from old.is_being_edited
   and new.items_updated_at is not distinct from old.items_updated_at
   and new.cancellation_reason is not distinct from old.cancellation_reason
   and new.pos_customer_id is not distinct from old.pos_customer_id
   and new.fujitsu_zone_id is not distinct from old.fujitsu_zone_id
   and new.fujitsu_address_id is not distinct from old.fujitsu_address_id;

  if only_bridge then
    return new;
  end if;

  -- Cancel first (terminal).
  if new.status is distinct from old.status
     and lower(coalesce(new.status, '')) in ('cancelled', 'canceled') then
    perform public.enqueue_fujitsu_sync(new.id, 'cancel');
    return new;
  end if;

  -- Items finalized after live edit (lock released + stamp).
  if new.items_updated_at is distinct from old.items_updated_at
     and coalesce(new.is_being_edited, false) = false then
    perform public.enqueue_fujitsu_sync(new.id, 'update_items');
  end if;

  -- Header fields (address / fees / payment / phones / notes-ish name).
  if new.address_details is distinct from old.address_details
     or new.delivery_fee is distinct from old.delivery_fee
     or new.payment_method is distinct from old.payment_method
     or new.customer_name is distinct from old.customer_name
     or new.customer_phone is distinct from old.customer_phone
     or new.fujitsu_address_id is distinct from old.fujitsu_address_id
     or new.fujitsu_zone_id is distinct from old.fujitsu_zone_id then
    perform public.enqueue_fujitsu_sync(new.id, 'update_header');
  end if;

  -- Preparer / driver assignment (even when status unchanged).
  if new.preparer_name is distinct from old.preparer_name
     and nullif(btrim(coalesce(new.preparer_name, '')), '') is not null then
    perform public.enqueue_fujitsu_sync(new.id, 'assign_preparer');
  end if;

  if new.driver_name is distinct from old.driver_name
     and nullif(btrim(coalesce(new.driver_name, '')), '') is not null then
    perform public.enqueue_fujitsu_sync(new.id, 'assign_driver');
  end if;

  -- Generic status transitions (not cancel — handled above).
  if new.status is distinct from old.status
     and lower(coalesce(new.status, '')) not in ('cancelled', 'canceled') then
    perform public.enqueue_fujitsu_sync(new.id, 'update_status');
  end if;

  return new;
end;
$$;

drop trigger if exists orders_fujitsu_queue_update on public.orders;
create trigger orders_fujitsu_queue_update
  before update on public.orders
  for each row
  execute function public.trg_orders_fujitsu_queue_update();

-- ---------------------------------------------------------------------------
-- 6) order_items changes → update_items (when not mid-edit)
-- ---------------------------------------------------------------------------
create or replace function public.trg_order_items_fujitsu_queue()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  oid uuid;
  editing boolean;
begin
  oid := coalesce(new.order_id, old.order_id);
  if oid is null then
    return coalesce(new, old);
  end if;

  select coalesce(o.is_being_edited, false)
  into editing
  from public.orders o
  where o.id = oid;

  if coalesce(editing, false) then
    -- apply_order_edit will stamp items_updated_at on the parent row.
    return coalesce(new, old);
  end if;

  perform public.enqueue_fujitsu_sync(oid, 'update_items');
  return coalesce(new, old);
end;
$$;

drop trigger if exists order_items_fujitsu_queue_ins on public.order_items;
create trigger order_items_fujitsu_queue_ins
  after insert on public.order_items
  for each row
  execute function public.trg_order_items_fujitsu_queue();

drop trigger if exists order_items_fujitsu_queue_upd on public.order_items;
create trigger order_items_fujitsu_queue_upd
  after update on public.order_items
  for each row
  execute function public.trg_order_items_fujitsu_queue();

drop trigger if exists order_items_fujitsu_queue_del on public.order_items;
create trigger order_items_fujitsu_queue_del
  after delete on public.order_items
  for each row
  execute function public.trg_order_items_fujitsu_queue();

-- ---------------------------------------------------------------------------
-- 7) Alternatives accepted/removed → update_items
-- ---------------------------------------------------------------------------
create or replace function public.trg_order_item_alternatives_fujitsu_queue()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op = 'UPDATE'
     and new.status is distinct from old.status
     and lower(coalesce(new.status, '')) in ('selected', 'removed') then
    perform public.enqueue_fujitsu_sync(new.order_id, 'update_items');
  end if;
  return new;
exception
  when undefined_table then
    return new;
  when others then
    return new;
end;
$$;

do $$
begin
  if to_regclass('public.order_item_alternatives') is not null then
    drop trigger if exists order_item_alternatives_fujitsu_queue
      on public.order_item_alternatives;
    create trigger order_item_alternatives_fujitsu_queue
      after update on public.order_item_alternatives
      for each row
      execute function public.trg_order_item_alternatives_fujitsu_queue();
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 8) Backfill: pending creates that never reached Fujitsu
-- ---------------------------------------------------------------------------
insert into public.fujitsu_sync_queue (order_id, action)
select o.id, 'create'
from public.orders o
where o.fujitsu_order_id is null
  and coalesce(o.status, '') not in ('cancelled', 'canceled')
  and not exists (
    select 1
    from public.fujitsu_sync_queue q
    where q.order_id = o.id
      and q.action = 'create'
      and q.status = 'pending'
  );

-- Stale item edits waiting for rebuild.
insert into public.fujitsu_sync_queue (order_id, action)
select o.id, 'update_items'
from public.orders o
where o.fujitsu_order_id is not null
  and o.fujitsu_order_id <> 'SKIPPED'
  and coalesce(o.is_being_edited, false) = false
  and o.items_updated_at is not null
  and (
    o.fujitsu_items_synced_at is null
    or o.items_updated_at > o.fujitsu_items_synced_at
  )
  and not exists (
    select 1
    from public.fujitsu_sync_queue q
    where q.order_id = o.id
      and q.action = 'update_items'
      and q.status = 'pending'
  );

notify pgrst, 'reload schema';
