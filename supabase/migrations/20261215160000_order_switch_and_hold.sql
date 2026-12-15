-- Preparer order switching + Admin/Reception official hold.
-- Safe additive schema only (no DROP/DELETE/TRUNCATE of data tables).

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

create index if not exists orders_is_switched_idx
  on public.orders (is_switched)
  where is_switched = true;

create index if not exists orders_is_on_hold_idx
  on public.orders (is_on_hold)
  where is_on_hold = true;

comment on column public.orders.is_switched is
  'Preparer temporarily switched away; prep timer keeps running unless is_on_hold.';
comment on column public.orders.is_on_hold is
  'Admin/Reception official hold; prep clock frozen and excluded from punctuality.';
comment on column public.orders.total_hold_seconds is
  'Cumulative seconds spent in official hold; subtracted from prep_duration / KPI.';

-- Finalize any open hold window into total_hold_seconds.
create or replace function public.finalize_order_hold(p_order_id uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  r public.orders%rowtype;
  v_extra integer := 0;
begin
  select * into r from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;

  if coalesce(r.is_on_hold, false) and r.hold_started_at is not null then
    v_extra := greatest(
      0,
      floor(extract(epoch from (timezone('utc', now()) - r.hold_started_at)))::integer
    );
  end if;

  update public.orders
  set
    total_hold_seconds = coalesce(total_hold_seconds, 0) + v_extra,
    is_on_hold = false,
    hold_started_at = null
  where id = p_order_id
  returning total_hold_seconds into v_extra;

  return coalesce(v_extra, 0);
end;
$$;

revoke all on function public.finalize_order_hold(uuid) from public, anon;
grant execute on function public.finalize_order_hold(uuid)
  to authenticated, service_role;

-- Stamp completion + KPI, subtracting official hold time from net duration.
create or replace function public.complete_order_prep(
  p_order_id uuid,
  p_set_ready boolean default true,
  p_completed_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  r public.orders%rowtype;
  v_done timestamptz := coalesce(p_completed_at, timezone('utc', now()));
  v_started timestamptz;
  v_items integer := 0;
  v_raw_duration integer;
  v_hold integer := 0;
  v_duration integer;
  v_score numeric(5, 2);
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

  -- Close any open hold before scoring so hold never penalizes punctuality.
  perform public.finalize_order_hold(p_order_id);

  select * into r from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;

  select count(*)::integer into v_items
  from public.order_items
  where order_id = p_order_id;

  v_started := coalesce(r.prep_started_at, r.created_at);
  if v_started is null then
    v_started := v_done;
  end if;

  v_raw_duration := greatest(
    0,
    floor(extract(epoch from (v_done - v_started)))::integer
  );
  v_hold := greatest(0, coalesce(r.total_hold_seconds, 0));
  v_duration := greatest(0, v_raw_duration - v_hold);
  v_score := public.compute_prep_score_pct(v_duration, v_items);

  update public.orders
  set
    prep_started_at = coalesce(prep_started_at, v_started),
    prep_completed_at = coalesce(prep_completed_at, v_done),
    prep_duration_seconds = coalesce(prep_duration_seconds, v_duration),
    prep_score_pct = coalesce(prep_score_pct, v_score),
    prep_item_count = coalesce(prep_item_count, v_items),
    is_switched = false,
    switch_reason = null,
    is_on_hold = false,
    hold_started_at = null,
    status = case
      when p_set_ready
        and lower(trim(coalesce(status, ''))) in (
          'pending', 'new', 'confirmed', 'preparing', 'processing'
        )
        then 'ready_for_delivery'
      else status
    end
  where id = p_order_id
  returning * into r;

  return jsonb_build_object(
    'id', r.id,
    'status', r.status,
    'prep_started_at', r.prep_started_at,
    'prep_completed_at', r.prep_completed_at,
    'prep_duration_seconds', r.prep_duration_seconds,
    'prep_score_pct', r.prep_score_pct,
    'prep_item_count', r.prep_item_count,
    'preparer_name', r.preparer_name,
    'total_hold_seconds', r.total_hold_seconds
  );
end;
$$;

revoke all on function public.complete_order_prep(uuid, boolean, timestamptz)
  from public, anon;
grant execute on function public.complete_order_prep(uuid, boolean, timestamptz)
  to authenticated, service_role;

notify pgrst, 'reload schema';
