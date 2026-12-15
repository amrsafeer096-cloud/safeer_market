-- Add missing switch/hold (+ related attribution) columns on public.orders.
-- Safe additive only: ADD COLUMN IF NOT EXISTS (no DROP/DELETE/TRUNCATE).

alter table public.orders
  add column if not exists is_switched boolean not null default false;

alter table public.orders
  add column if not exists switch_reason text;

alter table public.orders
  add column if not exists is_on_hold boolean not null default false;

alter table public.orders
  add column if not exists hold_reason text;

alter table public.orders
  add column if not exists hold_started_at timestamptz;

alter table public.orders
  add column if not exists total_hold_seconds integer not null default 0;

-- Used by preparer/driver attribution after staff login linking.
alter table public.orders
  add column if not exists preparer_id uuid references public.profiles (id)
    on delete set null;

alter table public.orders
  add column if not exists taker_staff_id uuid references public.staff (id)
    on delete set null;

create index if not exists orders_is_switched_idx
  on public.orders (is_switched)
  where is_switched = true;

create index if not exists orders_is_on_hold_idx
  on public.orders (is_on_hold)
  where is_on_hold = true;

create index if not exists orders_preparer_id_idx
  on public.orders (preparer_id)
  where preparer_id is not null;

create index if not exists orders_taker_staff_id_idx
  on public.orders (taker_staff_id)
  where taker_staff_id is not null;

notify pgrst, 'reload schema';
