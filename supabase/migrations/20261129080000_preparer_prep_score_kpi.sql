-- Cashier-triggered prep completion KPI fields + scoring helper.
-- Fair target: 300s base + 60s per item.
-- Safe to re-run.

alter table public.orders
  add column if not exists prep_started_at timestamptz,
  add column if not exists prep_duration_seconds integer,
  add column if not exists prep_score_pct numeric(5, 2),
  add column if not exists prep_item_count integer;

-- prep_completed_at already added in 20261119100000; ensure it exists.
alter table public.orders
  add column if not exists prep_completed_at timestamptz;

comment on column public.orders.prep_started_at is
  'When a preparer accepted / started preparing the order in the app.';
comment on column public.orders.prep_completed_at is
  'When prep finished (cashier auto-complete or admin override).';
comment on column public.orders.prep_duration_seconds is
  'prep_completed_at - prep_started_at in whole seconds.';
comment on column public.orders.prep_score_pct is
  'Preparer KPI 0–100 based on target_seconds = 300 + item_count * 60.';
comment on column public.orders.prep_item_count is
  'Order line count used for the prep score formula at completion time.';

create index if not exists orders_preparer_score_idx
  on public.orders (preparer_name, prep_completed_at desc)
  where prep_score_pct is not null;

-- Constants: 5 base minutes + 1 minute per item.
create or replace function public.compute_prep_score_pct(
  p_duration_seconds integer,
  p_item_count integer
)
returns numeric
language sql
immutable
as $$
  select case
    when p_duration_seconds is null or p_duration_seconds < 0 then null
    when greatest(coalesce(p_item_count, 0), 0) is null then null
    when p_duration_seconds <= (300 + greatest(coalesce(p_item_count, 0), 0) * 60)
      then 100.0::numeric
    when p_duration_seconds = 0 then 100.0::numeric
    else greatest(
      0::numeric,
      round(
        (
          (300 + greatest(coalesce(p_item_count, 0), 0) * 60)::numeric
          / p_duration_seconds::numeric
        ) * 100,
        1
      )
    )
  end;
$$;

revoke all on function public.compute_prep_score_pct(integer, integer)
  from public, anon;
grant execute on function public.compute_prep_score_pct(integer, integer)
  to authenticated, service_role;

-- Stamp completion + KPI. Optionally move status to ready_for_delivery.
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

  v_duration := greatest(
    0,
    floor(extract(epoch from (v_done - v_started)))::integer
  );
  v_score := public.compute_prep_score_pct(v_duration, v_items);

  update public.orders
  set
    prep_started_at = coalesce(prep_started_at, v_started),
    prep_completed_at = coalesce(prep_completed_at, v_done),
    prep_duration_seconds = coalesce(prep_duration_seconds, v_duration),
    prep_score_pct = coalesce(prep_score_pct, v_score),
    prep_item_count = coalesce(prep_item_count, v_items),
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
    'preparer_name', r.preparer_name
  );
end;
$$;

revoke all on function public.complete_order_prep(uuid, boolean, timestamptz)
  from public, anon;
grant execute on function public.complete_order_prep(uuid, boolean, timestamptz)
  to authenticated, service_role;

notify pgrst, 'reload schema';
