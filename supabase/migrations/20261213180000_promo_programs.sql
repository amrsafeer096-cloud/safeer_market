-- Phase 1: ترويج صنف programs created in Admin → bridged to Fujitsu retail.
-- No destructive ops; service_role bridge consumes fujitsu_promo_queue.

create table if not exists public.promo_programs (
  id uuid primary key default gen_random_uuid(),
  prom_type smallint not null default 3
    check (prom_type = 3), -- Phase 1: ترويج صنف only
  description text not null,
  start_at timestamptz not null,
  end_at timestamptz not null,
  status text not null default 'draft'
    check (status in (
      'draft',           -- saved in Supabase, awaiting Fujitsu write
      'pending_fujitsu', -- queued for local bridge INSERT
      'saved_fujitsu',   -- in retail with prom_post=0 (غير مستخدم)
      'approved',        -- prom_post=1 + app offers synced
      'failed'
    )),
  fujitsu_prom_id integer,
  created_by uuid references auth.users (id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  approved_at timestamptz,
  last_error text,
  constraint promo_programs_dates_chk check (end_at > start_at)
);

create index if not exists promo_programs_status_created_idx
  on public.promo_programs (status, created_at desc);

create index if not exists promo_programs_fujitsu_prom_id_idx
  on public.promo_programs (fujitsu_prom_id)
  where fujitsu_prom_id is not null;

comment on table public.promo_programs is
  'Admin-created Fujitsu ترويج صنف headers (Phase 1). Bridged via fujitsu_promo_queue.';

create table if not exists public.promo_program_items (
  id uuid primary key default gen_random_uuid(),
  program_id uuid not null references public.promo_programs (id) on delete cascade,
  line_no integer not null,
  barcode text not null,
  item_ean text,
  name text not null,
  unit_code integer,
  department integer,
  retail_price numeric not null check (retail_price > 0),
  offer_price numeric not null check (offer_price > 0),
  previous_offer_price numeric,
  cost_price numeric,
  pieces integer not null default 1,
  created_at timestamptz not null default timezone('utc', now()),
  unique (program_id, barcode),
  constraint promo_program_items_offer_lt_retail_chk
    check (offer_price < retail_price)
);

create index if not exists promo_program_items_program_id_idx
  on public.promo_program_items (program_id, line_no);

comment on table public.promo_program_items is
  'Line items for promo_programs (سعر البيع / سعر العرض).';

create table if not exists public.fujitsu_promo_queue (
  id bigserial primary key,
  program_id uuid not null references public.promo_programs (id) on delete cascade,
  action text not null
    check (action in ('create', 'approve')),
  status text not null default 'pending'
    check (status in ('pending', 'processing', 'done', 'failed')),
  attempts int not null default 0,
  last_error text,
  created_at timestamptz not null default timezone('utc', now()),
  processed_at timestamptz
);

create index if not exists fujitsu_promo_queue_pending_idx
  on public.fujitsu_promo_queue (id asc)
  where status = 'pending';

create index if not exists fujitsu_promo_queue_program_action_pending_idx
  on public.fujitsu_promo_queue (program_id, action)
  where status = 'pending';

comment on table public.fujitsu_promo_queue is
  'App→Fujitsu promo jobs. Consumed by sync_promos_to_fujitsu.py (INSERT/UPDATE only).';

alter table public.promo_programs enable row level security;
alter table public.promo_program_items enable row level security;
alter table public.fujitsu_promo_queue enable row level security;

drop policy if exists promo_programs_admin_all on public.promo_programs;
create policy promo_programs_admin_all
  on public.promo_programs
  for all
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

drop policy if exists promo_program_items_admin_all on public.promo_program_items;
create policy promo_program_items_admin_all
  on public.promo_program_items
  for all
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

drop policy if exists fujitsu_promo_queue_admin_select on public.fujitsu_promo_queue;
create policy fujitsu_promo_queue_admin_select
  on public.fujitsu_promo_queue
  for select
  to authenticated
  using (public.is_admin());

grant select, insert, update on public.promo_programs to authenticated;
grant select, insert, update, delete on public.promo_program_items to authenticated;
grant select on public.fujitsu_promo_queue to authenticated;
grant all on public.promo_programs to service_role;
grant all on public.promo_program_items to service_role;
grant all on public.fujitsu_promo_queue to service_role;
grant usage, select on sequence public.fujitsu_promo_queue_id_seq to service_role;

-- Enqueue helper (dedupe pending same program + action).
create or replace function public.enqueue_fujitsu_promo(
  p_program_id uuid,
  p_action text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_program_id is null or p_action is null or btrim(p_action) = '' then
    return;
  end if;

  if exists (
    select 1
    from public.fujitsu_promo_queue q
    where q.program_id = p_program_id
      and q.action = p_action
      and q.status = 'pending'
  ) then
    return;
  end if;

  insert into public.fujitsu_promo_queue (program_id, action)
  values (p_program_id, p_action);

  update public.promo_programs
  set status = case
        when p_action = 'create' then 'pending_fujitsu'
        else status
      end,
      updated_at = timezone('utc', now()),
      last_error = null
  where id = p_program_id;
exception
  when others then
    raise warning 'enqueue_fujitsu_promo(%) failed: %', p_action, sqlerrm;
end;
$$;

grant execute on function public.enqueue_fujitsu_promo(uuid, text) to authenticated;
grant execute on function public.enqueue_fujitsu_promo(uuid, text) to service_role;

-- Keep a preview of the next Fujitsu prom_id (bridge refreshes this).
insert into public.app_settings (key, value)
values (
  'fujitsu_promo_meta',
  jsonb_build_object(
    'next_prom_id', null,
    'last_synced_at', null
  )
)
on conflict (key) do nothing;

notify pgrst, 'reload schema';
