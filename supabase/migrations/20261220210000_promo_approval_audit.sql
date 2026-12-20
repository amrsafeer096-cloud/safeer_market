-- ترويج صنف: lightweight approval audit trail for «فحص الأسعار قبل الاعتماد».
-- Additive only: ADD COLUMN IF NOT EXISTS. No DROP / DELETE / TRUNCATE.

alter table public.promo_programs
  add column if not exists approved_by text;

alter table public.promo_programs
  add column if not exists last_edited_by text;

alter table public.promo_programs
  add column if not exists below_cost_override_count integer not null default 0;

alter table public.promo_programs
  add column if not exists extreme_discount_override_count integer not null default 0;

comment on column public.promo_programs.approved_by is
  'Display name of whoever pressed «اعتماد وتنشيط» (shift staff or account).';
comment on column public.promo_programs.last_edited_by is
  'Display name of whoever last saved the draft.';
comment on column public.promo_programs.below_cost_override_count is
  'Items approved past the audit gate while offer < last cost.';
comment on column public.promo_programs.extreme_discount_override_count is
  'Items approved past the audit gate with a discount of 50% or more.';

notify pgrst, 'reload schema';
