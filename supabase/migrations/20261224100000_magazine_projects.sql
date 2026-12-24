-- «حفظ واستكمال مشاريع المجلة»: saved Magazine Studio projects.
-- Additive only: CREATE TABLE / INDEX IF NOT EXISTS, guarded CREATE POLICY,
-- GRANT. Soft delete (is_deleted) — no DROP / DELETE / TRUNCATE anywhere.
--
-- state_json holds the full studio state. Images are never inlined: they are
-- stored as `asset:<project_id>/<file>` references to the public `magazines`
-- bucket path `magazine_assets/<project_id>/<file>` (Local Hub mode serves
-- the same path from local_hub/magazine_assets and uploads it when online).

create table if not exists public.magazine_projects (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  program_ids jsonb not null default '[]'::jsonb,
  program_labels jsonb not null default '[]'::jsonb,
  state_json jsonb not null default '{}'::jsonb,
  total_pages integer not null default 0,
  saved_pages_count integer not null default 0,
  last_active_page_index integer not null default 0,
  thumbnail_url text,
  created_by text,
  updated_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  is_deleted boolean not null default false,
  deleted_at timestamptz
);

-- Re-runs on an older copy of the table only add what is missing.
alter table public.magazine_projects
  add column if not exists program_labels jsonb not null default '[]'::jsonb;
alter table public.magazine_projects
  add column if not exists last_active_page_index integer not null default 0;
alter table public.magazine_projects
  add column if not exists thumbnail_url text;
alter table public.magazine_projects
  add column if not exists deleted_at timestamptz;

comment on table public.magazine_projects is
  'Magazine Studio projects (إنشاء مجلة عروض). Soft delete only via is_deleted.';
comment on column public.magazine_projects.state_json is
  'Serialized studio state; images are asset:<project_id>/<file> references.';

create index if not exists magazine_projects_live_updated_idx
  on public.magazine_projects (is_deleted, updated_at desc);

-- ---------- RLS: same audience as ترويج صنف (admin or can_manage_promotions)
alter table public.magazine_projects enable row level security;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'magazine_projects'
      and policyname = 'magazine_projects_staff_manage'
  ) then
    create policy magazine_projects_staff_manage
      on public.magazine_projects
      for all
      to authenticated
      using (public.can_manage_promo_programs())
      with check (public.can_manage_promo_programs());
  end if;
end;
$$;

-- No DELETE grant: projects are archived with is_deleted = true.
grant select, insert, update on public.magazine_projects to authenticated;
grant select, insert, update on public.magazine_projects to service_role;

-- ---------- Storage: card photos / supplier pages under magazine_assets/
insert into storage.buckets (id, name, public)
values ('magazines', 'magazines', true)
on conflict (id) do nothing;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'storage' and tablename = 'objects'
      and policyname = 'magazine_assets_staff_insert'
  ) then
    create policy magazine_assets_staff_insert
      on storage.objects
      for insert
      to authenticated
      with check (
        bucket_id = 'magazines'
        and name like 'magazine_assets/%'
        and public.can_manage_promo_programs()
      );
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'storage' and tablename = 'objects'
      and policyname = 'magazine_assets_staff_update'
  ) then
    create policy magazine_assets_staff_update
      on storage.objects
      for update
      to authenticated
      using (
        bucket_id = 'magazines'
        and name like 'magazine_assets/%'
        and public.can_manage_promo_programs()
      )
      with check (
        bucket_id = 'magazines'
        and name like 'magazine_assets/%'
        and public.can_manage_promo_programs()
      );
  end if;
end;
$$;

notify pgrst, 'reload schema';
