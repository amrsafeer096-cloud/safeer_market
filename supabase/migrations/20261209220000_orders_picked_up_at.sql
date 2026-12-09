-- Driver pickup / out-for-delivery timestamp for «وقت استلام الطيار».
alter table public.orders
  add column if not exists picked_up_at timestamptz;

comment on column public.orders.picked_up_at is
  'When the driver accepted / picked up the order (status → out_for_delivery).';

create index if not exists orders_picked_up_at_idx
  on public.orders (picked_up_at desc)
  where picked_up_at is not null;

-- Stamp picked_up_at the first time status is/becomes out_for_delivery.
create or replace function public.stamp_order_picked_up_at()
returns trigger
language plpgsql
as $$
begin
  if tg_op = 'INSERT' then
    if new.status is not distinct from 'out_for_delivery' then
      new.picked_up_at := coalesce(new.picked_up_at, timezone('utc', now()));
    end if;
    return new;
  end if;

  if new.status is not distinct from 'out_for_delivery'
     and (old.status is distinct from 'out_for_delivery') then
    new.picked_up_at := coalesce(new.picked_up_at, timezone('utc', now()));
  end if;
  return new;
end;
$$;

drop trigger if exists orders_stamp_picked_up_at on public.orders;
create trigger orders_stamp_picked_up_at
  before insert or update of status on public.orders
  for each row
  execute function public.stamp_order_picked_up_at();

-- Backfill: orders already out for delivery / delivered without a stamp.
update public.orders
set picked_up_at = coalesce(updated_at, created_at)
where picked_up_at is null
  and status in ('out_for_delivery', 'delivered');
