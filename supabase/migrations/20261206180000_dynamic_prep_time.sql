-- Dynamic order prep time (replaces the fixed 20-minute SLA).
--
--   allowed minutes = LEAST(45, GREATEST(10, 10 + item_count * 2))
--
-- 1 item -> 12, 3 -> 16, 10 -> 30, 18 or more -> 45. `item_count` is the
-- number of `order_items` lines. The Dart twin is calculateAllowedPrepMinutes
-- (lib/features/admin/domain/prep_time.dart); keep both in sync.

create or replace function public.calculate_allowed_prep_minutes(
  p_item_count integer
)
returns integer
language sql
immutable
as $$
  select least(45, greatest(10, 10 + greatest(coalesce(p_item_count, 0), 0) * 2));
$$;

comment on function public.calculate_allowed_prep_minutes(integer) is
  'Allowed prep minutes of an order: LEAST(45, GREATEST(10, 10 + items * 2)).';

grant execute on function public.calculate_allowed_prep_minutes(integer)
  to anon, authenticated, service_role;

-- The preparer KPI now measures against the same allowed time the app shows
-- (it used 300 s + 60 s per item). 100 % when the prep finished within the
-- allowed time, otherwise allowed / actual. Applies to preps completed from
-- now on; already stamped prep_score_pct values are left untouched.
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
    when p_duration_seconds <=
         public.calculate_allowed_prep_minutes(p_item_count) * 60
      then 100.0::numeric
    else greatest(
      0::numeric,
      round(
        (
          (public.calculate_allowed_prep_minutes(p_item_count) * 60)::numeric
          / p_duration_seconds::numeric
        ) * 100,
        1
      )
    )
  end;
$$;

comment on column public.orders.prep_score_pct is
  'Preparer KPI 0-100: 100 within calculate_allowed_prep_minutes(item_count), else allowed / actual. (Preps before 2026-12-06 used 300 s + 60 s per item.)';

notify pgrst, 'reload schema';
