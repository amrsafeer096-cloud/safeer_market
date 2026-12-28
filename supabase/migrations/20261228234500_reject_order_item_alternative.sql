-- Receiver can reject a pending substitute and keep the original order item.
-- Additive only: CREATE OR REPLACE FUNCTION. No DROP / DELETE / TRUNCATE.
-- Reuses order_item_alternatives.status = 'rejected'. Does not change order_items.

create or replace function public.reject_order_item_alternative(
  p_alternative_id uuid
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  alt public.order_item_alternatives%rowtype;
  allowed boolean := false;
begin
  select * into alt from public.order_item_alternatives
  where id = p_alternative_id for update;
  if not found or alt.status <> 'pending' then
    raise exception 'alternative_not_pending' using errcode = '22023';
  end if;

  select exists (
    select 1 from public.orders o
    where o.id = alt.order_id
      and (
        o.user_id = auth.uid()
        or public.is_admin()
        or exists (
          select 1 from public.profiles p
          where p.id = auth.uid()
            and p.role in ('admin', 'warehouse', 'cashier')
            and not coalesce(p.staff_disabled, false)
        )
        or exists (
          select 1 from public.device_staff_sessions d
          where d.auth_user_id = auth.uid()
        )
      )
  ) into allowed;
  if not allowed then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  update public.order_item_alternatives
  set status = 'rejected'
  where id = alt.id
    and status = 'pending';
end;
$$;

revoke all on function public.reject_order_item_alternative(uuid)
  from public, anon;
grant execute on function public.reject_order_item_alternative(uuid)
  to authenticated;

notify pgrst, 'reload schema';
