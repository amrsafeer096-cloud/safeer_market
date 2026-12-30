-- Preparer queue discipline: max 2 unfinished orders, overdue lockout and
-- oldest-first claiming. Twin of lib/features/admin/domain/preparer_queue_rules.dart.
-- Safe additive only. No DROP / DELETE / TRUNCATE.

create or replace function public.preparer_order_action(
  p_order_id uuid,
  p_action text,
  p_preparer_name text,
  p_since timestamptz,
  p_patch jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_name text := btrim(coalesce(p_preparer_name, ''));
  v_patch jsonb := coalesce(p_patch, '{}'::jsonb);
  v_target public.orders%rowtype;
  v_late public.orders%rowtype;
  v_first public.orders%rowtype;
  v_count integer := 0;
  v_busy boolean := false;
  v_label text;
  v_new text;
  v_status text;
  v_max_msg text := '⛔ وصلت للحد الأقصى (طلبين كحد أقصى للمحضر) — يجب إنهاء أحد الطلبين الحاليين أولاً';
begin
  if not public.is_dashboard_staff() then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if v_name = '' or p_since is null
     or p_action not in ('claim', 'switch', 'hold', 'reassign') then
    raise exception 'invalid preparer action' using errcode = '22023';
  end if;

  -- One preparer action at a time keeps the queue checks and the write atomic.
  perform pg_advisory_xact_lock(hashtext('safeer_preparer_queue'));

  select * into v_target from public.orders where id = p_order_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'already_claimed',
      'message', 'تم استلام هذا الطلب بالفعل — تم تحديث قائمة الطلبات');
  end if;
  v_status := lower(btrim(coalesce(v_target.status, '')));

  select count(*), coalesce(bool_or(not coalesce(o.is_switched, false)), false)
    into v_count, v_busy
  from public.orders o
  where o.created_at >= p_since
    and lower(btrim(coalesce(o.status, ''))) in ('preparing', 'processing')
    and o.prep_completed_at is null
    and btrim(coalesce(o.preparer_name, '')) = v_name;

  select o.* into v_late
  from public.orders o
  where o.created_at >= p_since
    and lower(btrim(coalesce(o.status, ''))) in ('preparing', 'processing')
    and o.prep_completed_at is null
    and btrim(coalesce(o.preparer_name, '')) = v_name
    and (p_action <> 'reassign'
         or btrim(coalesce(v_patch->>'preparer_name', '')) = v_name
         or o.id = p_order_id)
    and floor(extract(epoch from (now() - o.created_at)))
        - greatest(coalesce(o.total_hold_seconds, 0), 0)
        - (case when coalesce(o.is_on_hold, false) and o.hold_started_at is not null
                then greatest(floor(extract(epoch from (now() - o.hold_started_at))), 0)
                else 0 end)
        > public.calculate_allowed_prep_minutes(
            (select count(*)::integer from public.order_items i where i.order_id = o.id)
          ) * 60
  order by o.created_at asc, o.id asc
  limit 1;

  if p_action = 'claim' and (
       v_status not in ('pending', 'new')
       or btrim(coalesce(v_target.preparer_name, '')) <> ''
       or v_target.prep_completed_at is not null
       or v_target.created_at < p_since) then
    return jsonb_build_object('ok', false, 'code', 'already_claimed',
      'message', 'تم استلام هذا الطلب بالفعل — تم تحديث قائمة الطلبات');
  end if;

  if v_late.id is not null then
    v_label := coalesce(nullif(v_late.daily_order_number, 0)::text, left(v_late.id::text, 6));
    return jsonb_build_object('ok', false, 'code', 'overdue',
      'message', '⛔ لديك طلب متأخر (#' || v_label || ') — يجب إنهاؤه أولاً قبل تبديل أو استلام أي طلب آخر');
  end if;

  v_new := btrim(coalesce(v_patch->>'preparer_name', ''));
  if v_count >= 2 and (p_action <> 'reassign' or v_new = v_name) then
    return jsonb_build_object('ok', false, 'code', 'max_orders', 'message', v_max_msg);
  end if;

  if p_action = 'claim' then
    if v_busy then
      return jsonb_build_object('ok', false, 'code', 'busy',
        'message', 'لديك طلب قيد التجهيز حالياً، بدّل الأوردر أولاً أو أتمّ تجهيزه قبل بدء طلب جديد');
    end if;

    select o.* into v_first
    from public.orders o
    where o.created_at >= p_since
      and lower(btrim(coalesce(o.status, ''))) in ('pending', 'new')
      and btrim(coalesce(o.preparer_name, '')) = ''
      and o.prep_completed_at is null
    order by o.created_at asc, o.id asc
    limit 1;

    if v_first.id is distinct from p_order_id then
      v_label := coalesce(nullif(v_first.daily_order_number, 0)::text, left(v_first.id::text, 6));
      return jsonb_build_object('ok', false, 'code', 'fifo',
        'message', 'يجب استلام الطلب الأقدم أولاً (#' || v_label || ')');
    end if;

    update public.orders set
      status = 'preparing',
      preparer_name = p_preparer_name,
      prep_started_at = coalesce(prep_started_at, now()),
      preparer_id = coalesce(nullif(v_patch->>'preparer_id', '')::uuid, preparer_id),
      taker_name = case when btrim(coalesce(taker_name, '')) = ''
                        then coalesce(nullif(v_patch->>'taker_name', ''), p_preparer_name)
                        else taker_name end
    where id = p_order_id;
  elsif p_action = 'switch' then
    update public.orders set
      is_switched = true,
      switch_reason = nullif(v_patch->>'switch_reason', ''),
      last_switched_by = p_preparer_name,
      last_switched_at = now()
    where id = p_order_id;
  elsif p_action = 'hold' then
    update public.orders set
      is_on_hold = true,
      hold_reason = nullif(v_patch->>'hold_reason', ''),
      hold_started_at = now()
    where id = p_order_id;
  else
    if v_new = '' then
      raise exception 'invalid preparer' using errcode = '22023';
    end if;
    update public.orders set
      preparer_name = v_patch->>'preparer_name',
      last_preparer_changed_by = p_preparer_name,
      last_preparer_changed_at = now(),
      last_preparer_from = nullif(v_patch->>'last_preparer_from', '')
    where id = p_order_id;
  end if;

  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.preparer_order_action(uuid, text, text, timestamptz, jsonb) from public, anon;
grant execute on function public.preparer_order_action(uuid, text, text, timestamptz, jsonb) to authenticated, service_role;

notify pgrst, 'reload schema';
