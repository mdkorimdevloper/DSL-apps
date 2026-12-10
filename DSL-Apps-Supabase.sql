-- ============================================================
-- DSL Apps — FINAL DATABASE SCHEMA (fresh project)
-- Foundation: schema.sql (1) [primary, preserved] +
-- security/integration layer adapted from 001_dsl_schema.sql.
-- Run once in Supabase SQL Editor. Idempotent, non-destructive.
-- Frontend: anon key only. NEVER service_role in frontend/GitHub.
-- NOT production-certified until TESTING_CHECKLIST.md passes
-- in a staging Supabase project.
-- ============================================================

-- ============================================================
-- DSL-apps (Digital Skills Lab community app) — Supabase schema
-- Run once in Supabase Dashboard > SQL Editor > New query > Run.
-- Safe to re-run: tables use IF NOT EXISTS, policies are dropped
-- and recreated. Contains NO secrets.
--
-- Frontend must use ONLY the anon key. RLS below is the real guard.
-- NEVER put the service_role key in frontend/GitHub/chat.
-- ============================================================

create extension if not exists pgcrypto;

-- ---------- helpers ----------
create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- profiles is created first because is_admin() reads it.
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  phone text,
  avatar_url text,
  camp_id uuid,                       -- FK added after camps table exists
  block text,
  role text not null default 'user'
    check (role in ('user','volunteer','moderator','admin')),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.is_admin()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid() and role = 'admin' and is_active
  );
$$;

create or replace function public.is_staff()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.profiles
    where id = auth.uid() and role in ('admin','moderator') and is_active
  );
$$;

-- Auto-create a profile row when a user signs up.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  insert into public.profiles (id, full_name, phone)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name',''),
    new.raw_user_meta_data->>'phone'
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ============================================================
-- PHASE 1: core, camps/map, notices, settings
-- ============================================================
create table if not exists public.camps (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  code text unique,
  blocks_count int,
  latitude double precision,
  longitude double precision,
  description text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

do $$ begin
  alter table public.profiles
    add constraint profiles_camp_fk
    foreign key (camp_id) references public.camps(id) on delete set null;
exception when duplicate_object then null; end $$;

create table if not exists public.places (
  id uuid primary key default gen_random_uuid(),
  camp_id uuid references public.camps(id) on delete set null,
  name text not null,
  category text not null default 'facility'
    check (category in ('facility','business','home','office','health','education','other')),
  block text,
  latitude double precision,
  longitude double precision,
  phone text,
  description text,
  image_url text,
  created_by uuid references public.profiles(id) on delete set null,
  status text not null default 'active' check (status in ('pending','active','hidden')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.notices (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  body text not null default '',
  category text not null default 'announcement',
  image_url text,
  is_pinned boolean not null default false,
  status text not null default 'published' check (status in ('draft','published','archived')),
  published_at timestamptz,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.ads (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  image_url text,
  link_url text,
  placement text,
  is_active boolean not null default true,
  starts_at timestamptz,
  ends_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.app_settings (
  key text primary key,
  value jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.audit_log (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid references public.profiles(id) on delete set null,
  action text not null,
  entity text,
  entity_id text,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null,
  body text not null default '',
  link text,
  is_read boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ============================================================
-- PHASE 2: jobs, learning, marketplace
-- ============================================================
create table if not exists public.jobs (
  id uuid primary key default gen_random_uuid(),
  employer_id uuid references public.profiles(id) on delete set null,
  title text not null,
  company text,
  description text not null default '',
  location text,
  camp_id uuid references public.camps(id) on delete set null,
  job_type text check (job_type in ('full_time','part_time','contract','remote','volunteer','other')),
  salary_min numeric,
  salary_max numeric,
  currency text not null default 'BDT',
  contact_phone text,
  deadline date,
  status text not null default 'pending' check (status in ('pending','active','closed','rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.job_applications (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.jobs(id) on delete cascade,
  applicant_id uuid not null references public.profiles(id) on delete cascade,
  cover_letter text,
  resume_url text,
  status text not null default 'applied'
    check (status in ('applied','shortlisted','interview','accepted','rejected','withdrawn')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (job_id, applicant_id)
);

create table if not exists public.courses (
  id uuid primary key default gen_random_uuid(),
  instructor_id uuid references public.profiles(id) on delete set null,
  title text not null,
  description text not null default '',
  category text,
  level text check (level in ('beginner','intermediate','advanced')),
  language text not null default 'bn',
  cover_url text,
  price numeric not null default 0,
  currency text not null default 'BDT',
  status text not null default 'draft' check (status in ('draft','published','archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.enrollments (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  progress int not null default 0 check (progress between 0 and 100),
  status text not null default 'active' check (status in ('active','completed','dropped')),
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (course_id, user_id)
);

create table if not exists public.certificates (
  id uuid primary key default gen_random_uuid(),
  enrollment_id uuid not null references public.enrollments(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  course_id uuid not null references public.courses(id) on delete cascade,
  certificate_url text,
  issued_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.course_reviews (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  rating int not null check (rating between 1 and 5),
  comment text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (course_id, user_id)
);

create table if not exists public.live_classes (
  id uuid primary key default gen_random_uuid(),
  course_id uuid references public.courses(id) on delete set null,
  instructor_id uuid references public.profiles(id) on delete set null,
  title text not null,
  meeting_url text,
  starts_at timestamptz not null,
  ends_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.product_categories (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  icon text,
  sort_order int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  seller_id uuid not null references public.profiles(id) on delete cascade,
  category_id uuid references public.product_categories(id) on delete set null,
  title text not null,
  description text not null default '',
  price numeric not null check (price >= 0),
  currency text not null default 'BDT',
  image_urls text[] not null default '{}',
  location text,
  camp_id uuid references public.camps(id) on delete set null,
  contact_phone text,
  status text not null default 'pending' check (status in ('pending','active','sold','hidden','rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.product_favourites (
  user_id uuid not null references public.profiles(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, product_id)
);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  product_id uuid references public.products(id) on delete set null,
  buyer_id uuid not null references public.profiles(id) on delete cascade,
  seller_id uuid references public.profiles(id) on delete set null,
  quantity int not null default 1 check (quantity > 0),
  total_amount numeric,
  currency text not null default 'BDT',
  status text not null default 'placed'
    check (status in ('placed','confirmed','delivered','cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  target_type text not null check (target_type in ('product','post','comment','user','job','other')),
  target_id text not null,
  reason text not null,
  status text not null default 'open' check (status in ('open','reviewing','resolved','dismissed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ============================================================
-- PHASE 3: blood, emergency, missing, NGO, volunteer
-- ============================================================
create table if not exists public.blood_donors (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references public.profiles(id) on delete cascade,
  blood_group text not null check (blood_group in ('A+','A-','B+','B-','AB+','AB-','O+','O-')),
  camp_id uuid references public.camps(id) on delete set null,
  phone text,
  is_available boolean not null default true,
  is_public boolean not null default false,   -- donor opts in before phone is listed
  last_donated_at date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.blood_requests (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references public.profiles(id) on delete cascade,
  patient_name text,
  blood_group text not null check (blood_group in ('A+','A-','B+','B-','AB+','AB-','O+','O-')),
  bags_needed int not null default 1 check (bags_needed > 0),
  hospital text,
  camp_id uuid references public.camps(id) on delete set null,
  contact_phone text,
  needed_at timestamptz,
  status text not null default 'open' check (status in ('open','fulfilled','closed','cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.emergency_departments (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  camp_id uuid references public.camps(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.emergency_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid references public.profiles(id) on delete set null,
  department_id uuid references public.emergency_departments(id) on delete set null,
  category text not null default 'other',
  description text not null,
  camp_id uuid references public.camps(id) on delete set null,
  block text,
  latitude double precision,
  longitude double precision,
  contact_phone text,
  status text not null default 'new' check (status in ('new','in_progress','resolved','closed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.ngo_orgs (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  category text,
  description text not null default '',
  camp_id uuid references public.camps(id) on delete set null,
  phone text,
  email text,
  website text,
  logo_url text,
  status text not null default 'active' check (status in ('pending','active','hidden')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.help_requests (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references public.profiles(id) on delete cascade,
  org_id uuid references public.ngo_orgs(id) on delete set null,
  category text not null default 'other',
  description text not null,
  camp_id uuid references public.camps(id) on delete set null,
  contact_phone text,
  status text not null default 'open' check (status in ('open','in_progress','resolved','closed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.missing_children (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  child_name text not null,
  age int check (age between 0 and 18),
  gender text check (gender in ('male','female','other')),
  photo_url text,
  last_seen_at timestamptz,
  last_seen_place text,
  camp_id uuid references public.camps(id) on delete set null,
  description text,
  contact_phone text,   -- sensitive: only staff + reporter can read the row (see RLS)
  status text not null default 'missing' check (status in ('missing','found','closed')),
  is_public boolean not null default false,  -- staff approves before any public listing
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.volunteer_opportunities (
  id uuid primary key default gen_random_uuid(),
  org_id uuid references public.ngo_orgs(id) on delete set null,
  title text not null,
  description text not null default '',
  location text,
  starts_at timestamptz,
  status text not null default 'open' check (status in ('open','closed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.volunteers (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  opportunity_id uuid references public.volunteer_opportunities(id) on delete set null,
  skills text,
  status text not null default 'applied' check (status in ('applied','accepted','rejected','withdrawn')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, opportunity_id)
);

-- ============================================================
-- PHASE 4: social, payments, donations, subscriptions
-- ============================================================
create table if not exists public.social_groups (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  description text not null default '',
  cover_url text,
  created_by uuid references public.profiles(id) on delete set null,
  is_private boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.group_members (
  group_id uuid not null references public.social_groups(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('member','admin')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (group_id, user_id)
);

create table if not exists public.social_posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  group_id uuid references public.social_groups(id) on delete set null,
  body text not null default '',
  image_urls text[] not null default '{}',
  status text not null default 'published' check (status in ('pending','published','hidden','removed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.post_comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.social_posts(id) on delete cascade,
  author_id uuid not null references public.profiles(id) on delete cascade,
  body text not null,
  status text not null default 'published' check (status in ('published','hidden','removed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.post_likes (
  post_id uuid not null references public.social_posts(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (post_id, user_id)
);

create table if not exists public.stories (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  image_url text not null,
  expires_at timestamptz not null default (now() + interval '24 hours'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.payment_methods (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,          -- e.g. bKash, Nagad, Bank
  account_number text,                -- fill in dashboard; keep empty until real
  instructions text,
  is_active boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.plans (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  price numeric not null default 0,
  currency text not null default 'BDT',
  duration_days int not null default 30,
  features jsonb not null default '[]'::jsonb,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  plan_id uuid not null references public.plans(id) on delete restrict,
  status text not null default 'pending' check (status in ('pending','active','expired','cancelled')),
  starts_at timestamptz,
  ends_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  method_id uuid references public.payment_methods(id) on delete set null,
  purpose text not null default 'other' check (purpose in ('subscription','course','order','donation','other')),
  reference_id text,
  amount numeric not null check (amount >= 0),
  currency text not null default 'BDT',
  transaction_id text,
  sender_number text,
  -- A user can only CLAIM a payment. Only admin/server verification
  -- may move it to 'verified'. Never trust the frontend for this.
  status text not null default 'pending' check (status in ('pending','verified','rejected')),
  verified_by uuid references public.profiles(id) on delete set null,
  verified_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.donation_categories (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  description text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.donations (
  id uuid primary key default gen_random_uuid(),
  donor_id uuid references public.profiles(id) on delete set null,
  category_id uuid references public.donation_categories(id) on delete set null,
  payment_id uuid references public.payments(id) on delete set null,
  amount numeric not null check (amount >= 0),
  currency text not null default 'BDT',
  is_anonymous boolean not null default false,
  message text,
  status text not null default 'pending' check (status in ('pending','verified','rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.usage_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles(id) on delete set null,
  event text not null,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------- guard triggers: stop privilege escalation ----------
-- A user must not promote themselves to admin by updating profiles.
create or replace function public.guard_profile_role()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if new.role is distinct from old.role
     and auth.uid() is not null and not public.is_admin() then
    raise exception 'Only an admin can change roles';
  end if;
  return new;
end;
$$;
drop trigger if exists guard_profile_role on public.profiles;
create trigger guard_profile_role before update on public.profiles
  for each row execute function public.guard_profile_role();

-- Only staff may mark a missing-child post public.
create or replace function public.guard_missing_public()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if new.is_public is distinct from old.is_public
     and auth.uid() is not null and not public.is_staff() then
    raise exception 'Only staff can publish a missing-child post';
  end if;
  return new;
end;
$$;
drop trigger if exists guard_missing_public on public.missing_children;
create trigger guard_missing_public before update on public.missing_children
  for each row execute function public.guard_missing_public();

-- ---------- indexes ----------
create index if not exists idx_profiles_role on public.profiles(role);
create index if not exists idx_places_camp on public.places(camp_id);
create index if not exists idx_notices_status on public.notices(status, is_pinned);
create index if not exists idx_jobs_status on public.jobs(status, created_at desc);
create index if not exists idx_jobs_employer on public.jobs(employer_id);
create index if not exists idx_apps_job on public.job_applications(job_id);
create index if not exists idx_apps_applicant on public.job_applications(applicant_id);
create index if not exists idx_courses_status on public.courses(status);
create index if not exists idx_enroll_user on public.enrollments(user_id);
create index if not exists idx_products_status on public.products(status, created_at desc);
create index if not exists idx_products_seller on public.products(seller_id);
create index if not exists idx_orders_buyer on public.orders(buyer_id);
create index if not exists idx_blood_donors_group on public.blood_donors(blood_group, is_available);
create index if not exists idx_blood_requests_status on public.blood_requests(status, blood_group);
create index if not exists idx_emergency_status on public.emergency_reports(status, created_at desc);
create index if not exists idx_help_status on public.help_requests(status);
create index if not exists idx_missing_status on public.missing_children(status, is_public);
create index if not exists idx_posts_created on public.social_posts(status, created_at desc);
create index if not exists idx_comments_post on public.post_comments(post_id);
create index if not exists idx_payments_user on public.payments(user_id, status);
create index if not exists idx_notifications_user on public.notifications(user_id, is_read);
create index if not exists idx_reports_status on public.reports(status);

-- ---------- updated_at triggers (all tables that have the column) ----------
do $$
declare t text;
begin
  foreach t in array array[
    'profiles','camps','places','notices','ads','app_settings','audit_log',
    'notifications','jobs','job_applications','courses','enrollments',
    'certificates','course_reviews','live_classes','product_categories',
    'products','product_favourites','orders','reports','blood_donors',
    'blood_requests','emergency_departments','emergency_reports','ngo_orgs',
    'help_requests','missing_children','volunteer_opportunities','volunteers',
    'social_groups','group_members','social_posts','post_comments',
    'post_likes','stories','payment_methods','plans','subscriptions',
    'payments','donation_categories','donations','usage_events'
  ] loop
    execute format('drop trigger if exists set_updated_at on public.%I', t);
    execute format(
      'create trigger set_updated_at before update on public.%I
       for each row execute function public.set_updated_at()', t);
  end loop;
end $$;

-- ============================================================
-- Row Level Security: enabled on EVERY table.
-- Public read only where listed; owner writes own rows;
-- staff = admin/moderator, admin = full control.
-- ============================================================
alter table public.profiles enable row level security;
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select using (auth.uid() is not null);
drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert on public.profiles for insert with check (id = auth.uid());
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update using (id = auth.uid() or public.is_admin()) with check (id = auth.uid() or public.is_admin());
drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete on public.profiles for delete using (public.is_admin());
alter table public.camps enable row level security;
drop policy if exists camps_select on public.camps;
create policy camps_select on public.camps for select using (true);
drop policy if exists camps_insert on public.camps;
create policy camps_insert on public.camps for insert with check (public.is_admin());
drop policy if exists camps_update on public.camps;
create policy camps_update on public.camps for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists camps_delete on public.camps;
create policy camps_delete on public.camps for delete using (public.is_admin());
alter table public.places enable row level security;
drop policy if exists places_select on public.places;
create policy places_select on public.places for select using (status='active' or created_by=auth.uid() or public.is_staff());
drop policy if exists places_insert on public.places;
create policy places_insert on public.places for insert with check (created_by=auth.uid() or public.is_staff());
drop policy if exists places_update on public.places;
create policy places_update on public.places for update using (created_by=auth.uid() or public.is_staff()) with check (created_by=auth.uid() or public.is_staff());
drop policy if exists places_delete on public.places;
create policy places_delete on public.places for delete using (created_by=auth.uid() or public.is_admin());
alter table public.notices enable row level security;
drop policy if exists notices_select on public.notices;
create policy notices_select on public.notices for select using (status='published' or public.is_staff());
drop policy if exists notices_insert on public.notices;
create policy notices_insert on public.notices for insert with check (public.is_staff());
drop policy if exists notices_update on public.notices;
create policy notices_update on public.notices for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists notices_delete on public.notices;
create policy notices_delete on public.notices for delete using (public.is_admin());
alter table public.ads enable row level security;
drop policy if exists ads_select on public.ads;
create policy ads_select on public.ads for select using (is_active or public.is_staff());
drop policy if exists ads_insert on public.ads;
create policy ads_insert on public.ads for insert with check (public.is_admin());
drop policy if exists ads_update on public.ads;
create policy ads_update on public.ads for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists ads_delete on public.ads;
create policy ads_delete on public.ads for delete using (public.is_admin());
alter table public.app_settings enable row level security;
drop policy if exists app_settings_select on public.app_settings;
create policy app_settings_select on public.app_settings for select using (true);
drop policy if exists app_settings_insert on public.app_settings;
create policy app_settings_insert on public.app_settings for insert with check (public.is_admin());
drop policy if exists app_settings_update on public.app_settings;
create policy app_settings_update on public.app_settings for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists app_settings_delete on public.app_settings;
create policy app_settings_delete on public.app_settings for delete using (public.is_admin());
alter table public.audit_log enable row level security;
drop policy if exists audit_log_select on public.audit_log;
create policy audit_log_select on public.audit_log for select using (public.is_staff());
drop policy if exists audit_log_insert on public.audit_log;
create policy audit_log_insert on public.audit_log for insert with check (actor_id=auth.uid());
drop policy if exists audit_log_update on public.audit_log;
create policy audit_log_update on public.audit_log for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists audit_log_delete on public.audit_log;
create policy audit_log_delete on public.audit_log for delete using (public.is_admin());
alter table public.notifications enable row level security;
drop policy if exists notifications_select on public.notifications;
create policy notifications_select on public.notifications for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists notifications_insert on public.notifications;
create policy notifications_insert on public.notifications for insert with check (public.is_staff());
drop policy if exists notifications_update on public.notifications;
create policy notifications_update on public.notifications for update using (user_id = auth.uid() or public.is_admin()) with check (user_id = auth.uid() or public.is_admin());
drop policy if exists notifications_delete on public.notifications;
create policy notifications_delete on public.notifications for delete using (user_id = auth.uid() or public.is_admin());
alter table public.jobs enable row level security;
drop policy if exists jobs_select on public.jobs;
create policy jobs_select on public.jobs for select using (status='active' or employer_id=auth.uid() or public.is_staff());
drop policy if exists jobs_insert on public.jobs;
create policy jobs_insert on public.jobs for insert with check (employer_id=auth.uid() or public.is_staff());
drop policy if exists jobs_update on public.jobs;
create policy jobs_update on public.jobs for update using (employer_id=auth.uid() or public.is_staff()) with check (employer_id=auth.uid() or public.is_staff());
drop policy if exists jobs_delete on public.jobs;
create policy jobs_delete on public.jobs for delete using (employer_id=auth.uid() or public.is_admin());
alter table public.job_applications enable row level security;
drop policy if exists job_applications_select on public.job_applications;
create policy job_applications_select on public.job_applications for select using (applicant_id=auth.uid() or public.is_staff() or exists(select 1 from public.jobs j where j.id=job_id and j.employer_id=auth.uid()));
drop policy if exists job_applications_insert on public.job_applications;
create policy job_applications_insert on public.job_applications for insert with check (applicant_id=auth.uid());
drop policy if exists job_applications_update on public.job_applications;
create policy job_applications_update on public.job_applications for update using (applicant_id=auth.uid() or public.is_staff() or exists(select 1 from public.jobs j where j.id=job_id and j.employer_id=auth.uid())) with check (applicant_id=auth.uid() or public.is_staff() or exists(select 1 from public.jobs j where j.id=job_id and j.employer_id=auth.uid()));
drop policy if exists job_applications_delete on public.job_applications;
create policy job_applications_delete on public.job_applications for delete using (applicant_id=auth.uid() or public.is_admin());
alter table public.courses enable row level security;
drop policy if exists courses_select on public.courses;
create policy courses_select on public.courses for select using (status='published' or instructor_id=auth.uid() or public.is_staff());
drop policy if exists courses_insert on public.courses;
create policy courses_insert on public.courses for insert with check (instructor_id=auth.uid() or public.is_staff());
drop policy if exists courses_update on public.courses;
create policy courses_update on public.courses for update using (instructor_id=auth.uid() or public.is_staff()) with check (instructor_id=auth.uid() or public.is_staff());
drop policy if exists courses_delete on public.courses;
create policy courses_delete on public.courses for delete using (instructor_id=auth.uid() or public.is_admin());
alter table public.enrollments enable row level security;
drop policy if exists enrollments_select on public.enrollments;
create policy enrollments_select on public.enrollments for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists enrollments_insert on public.enrollments;
create policy enrollments_insert on public.enrollments for insert with check (user_id=auth.uid());
drop policy if exists enrollments_update on public.enrollments;
create policy enrollments_update on public.enrollments for update using (user_id=auth.uid() or public.is_staff()) with check (user_id=auth.uid() or public.is_staff());
drop policy if exists enrollments_delete on public.enrollments;
create policy enrollments_delete on public.enrollments for delete using (user_id = auth.uid() or public.is_admin());
alter table public.certificates enable row level security;
drop policy if exists certificates_select on public.certificates;
create policy certificates_select on public.certificates for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists certificates_insert on public.certificates;
create policy certificates_insert on public.certificates for insert with check (public.is_staff());
drop policy if exists certificates_update on public.certificates;
create policy certificates_update on public.certificates for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists certificates_delete on public.certificates;
create policy certificates_delete on public.certificates for delete using (public.is_admin());
alter table public.course_reviews enable row level security;
drop policy if exists course_reviews_select on public.course_reviews;
create policy course_reviews_select on public.course_reviews for select using (true);
drop policy if exists course_reviews_insert on public.course_reviews;
create policy course_reviews_insert on public.course_reviews for insert with check (user_id=auth.uid());
drop policy if exists course_reviews_update on public.course_reviews;
create policy course_reviews_update on public.course_reviews for update using (user_id=auth.uid() or public.is_staff()) with check (user_id=auth.uid() or public.is_staff());
drop policy if exists course_reviews_delete on public.course_reviews;
create policy course_reviews_delete on public.course_reviews for delete using (user_id=auth.uid() or public.is_admin());
alter table public.live_classes enable row level security;
drop policy if exists live_classes_select on public.live_classes;
create policy live_classes_select on public.live_classes for select using (true);
drop policy if exists live_classes_insert on public.live_classes;
create policy live_classes_insert on public.live_classes for insert with check (instructor_id=auth.uid() or public.is_staff());
drop policy if exists live_classes_update on public.live_classes;
create policy live_classes_update on public.live_classes for update using (instructor_id=auth.uid() or public.is_staff()) with check (instructor_id=auth.uid() or public.is_staff());
drop policy if exists live_classes_delete on public.live_classes;
create policy live_classes_delete on public.live_classes for delete using (instructor_id=auth.uid() or public.is_admin());
alter table public.product_categories enable row level security;
drop policy if exists product_categories_select on public.product_categories;
create policy product_categories_select on public.product_categories for select using (true);
drop policy if exists product_categories_insert on public.product_categories;
create policy product_categories_insert on public.product_categories for insert with check (public.is_admin());
drop policy if exists product_categories_update on public.product_categories;
create policy product_categories_update on public.product_categories for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists product_categories_delete on public.product_categories;
create policy product_categories_delete on public.product_categories for delete using (public.is_admin());
alter table public.products enable row level security;
drop policy if exists products_select on public.products;
create policy products_select on public.products for select using (status='active' or seller_id=auth.uid() or public.is_staff());
drop policy if exists products_insert on public.products;
create policy products_insert on public.products for insert with check (seller_id=auth.uid() or public.is_staff());
drop policy if exists products_update on public.products;
create policy products_update on public.products for update using (seller_id=auth.uid() or public.is_staff()) with check (seller_id=auth.uid() or public.is_staff());
drop policy if exists products_delete on public.products;
create policy products_delete on public.products for delete using (seller_id=auth.uid() or public.is_admin());
alter table public.product_favourites enable row level security;
drop policy if exists product_favourites_select on public.product_favourites;
create policy product_favourites_select on public.product_favourites for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists product_favourites_insert on public.product_favourites;
create policy product_favourites_insert on public.product_favourites for insert with check (user_id=auth.uid());
drop policy if exists product_favourites_update on public.product_favourites;
create policy product_favourites_update on public.product_favourites for update using (user_id=auth.uid()) with check (user_id=auth.uid());
drop policy if exists product_favourites_delete on public.product_favourites;
create policy product_favourites_delete on public.product_favourites for delete using (user_id=auth.uid());
alter table public.orders enable row level security;
drop policy if exists orders_select on public.orders;
create policy orders_select on public.orders for select using (buyer_id=auth.uid() or seller_id=auth.uid() or public.is_staff());
drop policy if exists orders_insert on public.orders;
create policy orders_insert on public.orders for insert with check (buyer_id=auth.uid());
drop policy if exists orders_update on public.orders;
create policy orders_update on public.orders for update using (buyer_id=auth.uid() or seller_id=auth.uid() or public.is_staff()) with check (buyer_id=auth.uid() or seller_id=auth.uid() or public.is_staff());
drop policy if exists orders_delete on public.orders;
create policy orders_delete on public.orders for delete using (public.is_admin());
alter table public.reports enable row level security;
drop policy if exists reports_select on public.reports;
create policy reports_select on public.reports for select using (reporter_id=auth.uid() or public.is_staff());
drop policy if exists reports_insert on public.reports;
create policy reports_insert on public.reports for insert with check (reporter_id=auth.uid());
drop policy if exists reports_update on public.reports;
create policy reports_update on public.reports for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists reports_delete on public.reports;
create policy reports_delete on public.reports for delete using (public.is_admin());
alter table public.blood_donors enable row level security;
drop policy if exists blood_donors_select on public.blood_donors;
create policy blood_donors_select on public.blood_donors for select using (is_public or user_id=auth.uid() or public.is_staff());
drop policy if exists blood_donors_insert on public.blood_donors;
create policy blood_donors_insert on public.blood_donors for insert with check (user_id=auth.uid());
drop policy if exists blood_donors_update on public.blood_donors;
create policy blood_donors_update on public.blood_donors for update using (user_id=auth.uid() or public.is_staff()) with check (user_id=auth.uid() or public.is_staff());
drop policy if exists blood_donors_delete on public.blood_donors;
create policy blood_donors_delete on public.blood_donors for delete using (user_id=auth.uid() or public.is_admin());
alter table public.blood_requests enable row level security;
drop policy if exists blood_requests_select on public.blood_requests;
create policy blood_requests_select on public.blood_requests for select using (status='open' or requester_id=auth.uid() or public.is_staff());
drop policy if exists blood_requests_insert on public.blood_requests;
create policy blood_requests_insert on public.blood_requests for insert with check (requester_id=auth.uid());
drop policy if exists blood_requests_update on public.blood_requests;
create policy blood_requests_update on public.blood_requests for update using (requester_id=auth.uid() or public.is_staff()) with check (requester_id=auth.uid() or public.is_staff());
drop policy if exists blood_requests_delete on public.blood_requests;
create policy blood_requests_delete on public.blood_requests for delete using (requester_id=auth.uid() or public.is_admin());
alter table public.emergency_departments enable row level security;
drop policy if exists emergency_departments_select on public.emergency_departments;
create policy emergency_departments_select on public.emergency_departments for select using (true);
drop policy if exists emergency_departments_insert on public.emergency_departments;
create policy emergency_departments_insert on public.emergency_departments for insert with check (public.is_admin());
drop policy if exists emergency_departments_update on public.emergency_departments;
create policy emergency_departments_update on public.emergency_departments for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists emergency_departments_delete on public.emergency_departments;
create policy emergency_departments_delete on public.emergency_departments for delete using (public.is_admin());
alter table public.emergency_reports enable row level security;
drop policy if exists emergency_reports_select on public.emergency_reports;
create policy emergency_reports_select on public.emergency_reports for select using (reporter_id=auth.uid() or public.is_staff());
drop policy if exists emergency_reports_insert on public.emergency_reports;
create policy emergency_reports_insert on public.emergency_reports for insert with check (reporter_id=auth.uid());
drop policy if exists emergency_reports_update on public.emergency_reports;
create policy emergency_reports_update on public.emergency_reports for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists emergency_reports_delete on public.emergency_reports;
create policy emergency_reports_delete on public.emergency_reports for delete using (public.is_admin());
alter table public.ngo_orgs enable row level security;
drop policy if exists ngo_orgs_select on public.ngo_orgs;
create policy ngo_orgs_select on public.ngo_orgs for select using (status='active' or public.is_staff());
drop policy if exists ngo_orgs_insert on public.ngo_orgs;
create policy ngo_orgs_insert on public.ngo_orgs for insert with check (public.is_staff());
drop policy if exists ngo_orgs_update on public.ngo_orgs;
create policy ngo_orgs_update on public.ngo_orgs for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists ngo_orgs_delete on public.ngo_orgs;
create policy ngo_orgs_delete on public.ngo_orgs for delete using (public.is_admin());
alter table public.help_requests enable row level security;
drop policy if exists help_requests_select on public.help_requests;
create policy help_requests_select on public.help_requests for select using (requester_id=auth.uid() or public.is_staff());
drop policy if exists help_requests_insert on public.help_requests;
create policy help_requests_insert on public.help_requests for insert with check (requester_id=auth.uid());
drop policy if exists help_requests_update on public.help_requests;
create policy help_requests_update on public.help_requests for update using (requester_id=auth.uid() or public.is_staff()) with check (requester_id=auth.uid() or public.is_staff());
drop policy if exists help_requests_delete on public.help_requests;
create policy help_requests_delete on public.help_requests for delete using (requester_id=auth.uid() or public.is_admin());
alter table public.missing_children enable row level security;
drop policy if exists missing_children_select on public.missing_children;
create policy missing_children_select on public.missing_children for select using (is_public or reporter_id=auth.uid() or public.is_staff());
drop policy if exists missing_children_insert on public.missing_children;
create policy missing_children_insert on public.missing_children for insert with check (reporter_id=auth.uid());
drop policy if exists missing_children_update on public.missing_children;
create policy missing_children_update on public.missing_children for update using (reporter_id=auth.uid() or public.is_staff()) with check (reporter_id=auth.uid() or public.is_staff());
drop policy if exists missing_children_delete on public.missing_children;
create policy missing_children_delete on public.missing_children for delete using (reporter_id=auth.uid() or public.is_admin());
alter table public.volunteer_opportunities enable row level security;
drop policy if exists volunteer_opportunities_select on public.volunteer_opportunities;
create policy volunteer_opportunities_select on public.volunteer_opportunities for select using (status='open' or public.is_staff());
drop policy if exists volunteer_opportunities_insert on public.volunteer_opportunities;
create policy volunteer_opportunities_insert on public.volunteer_opportunities for insert with check (public.is_staff());
drop policy if exists volunteer_opportunities_update on public.volunteer_opportunities;
create policy volunteer_opportunities_update on public.volunteer_opportunities for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists volunteer_opportunities_delete on public.volunteer_opportunities;
create policy volunteer_opportunities_delete on public.volunteer_opportunities for delete using (public.is_admin());
alter table public.volunteers enable row level security;
drop policy if exists volunteers_select on public.volunteers;
create policy volunteers_select on public.volunteers for select using (user_id=auth.uid() or public.is_staff());
drop policy if exists volunteers_insert on public.volunteers;
create policy volunteers_insert on public.volunteers for insert with check (user_id=auth.uid());
drop policy if exists volunteers_update on public.volunteers;
create policy volunteers_update on public.volunteers for update using (user_id=auth.uid() or public.is_staff()) with check (user_id=auth.uid() or public.is_staff());
drop policy if exists volunteers_delete on public.volunteers;
create policy volunteers_delete on public.volunteers for delete using (user_id=auth.uid() or public.is_admin());
alter table public.social_groups enable row level security;
drop policy if exists social_groups_select on public.social_groups;
create policy social_groups_select on public.social_groups for select using (not is_private or created_by=auth.uid() or public.is_staff() or exists(select 1 from public.group_members m where m.group_id=id and m.user_id=auth.uid()));
drop policy if exists social_groups_insert on public.social_groups;
create policy social_groups_insert on public.social_groups for insert with check (created_by=auth.uid() or public.is_staff());
drop policy if exists social_groups_update on public.social_groups;
create policy social_groups_update on public.social_groups for update using (created_by=auth.uid() or public.is_staff()) with check (created_by=auth.uid() or public.is_staff());
drop policy if exists social_groups_delete on public.social_groups;
create policy social_groups_delete on public.social_groups for delete using (created_by=auth.uid() or public.is_admin());
alter table public.group_members enable row level security;
drop policy if exists group_members_select on public.group_members;
create policy group_members_select on public.group_members for select using (auth.uid() is not null);
drop policy if exists group_members_insert on public.group_members;
create policy group_members_insert on public.group_members for insert with check (user_id=auth.uid() or public.is_staff());
drop policy if exists group_members_update on public.group_members;
create policy group_members_update on public.group_members for update using (user_id=auth.uid() or public.is_staff()) with check (user_id=auth.uid() or public.is_staff());
drop policy if exists group_members_delete on public.group_members;
create policy group_members_delete on public.group_members for delete using (user_id=auth.uid() or public.is_staff());
alter table public.social_posts enable row level security;
drop policy if exists social_posts_select on public.social_posts;
create policy social_posts_select on public.social_posts for select using (status='published' or author_id=auth.uid() or public.is_staff());
drop policy if exists social_posts_insert on public.social_posts;
create policy social_posts_insert on public.social_posts for insert with check (author_id=auth.uid());
drop policy if exists social_posts_update on public.social_posts;
create policy social_posts_update on public.social_posts for update using (author_id=auth.uid() or public.is_staff()) with check (author_id=auth.uid() or public.is_staff());
drop policy if exists social_posts_delete on public.social_posts;
create policy social_posts_delete on public.social_posts for delete using (author_id=auth.uid() or public.is_admin());
alter table public.post_comments enable row level security;
drop policy if exists post_comments_select on public.post_comments;
create policy post_comments_select on public.post_comments for select using (status='published' or author_id=auth.uid() or public.is_staff());
drop policy if exists post_comments_insert on public.post_comments;
create policy post_comments_insert on public.post_comments for insert with check (author_id=auth.uid());
drop policy if exists post_comments_update on public.post_comments;
create policy post_comments_update on public.post_comments for update using (author_id=auth.uid() or public.is_staff()) with check (author_id=auth.uid() or public.is_staff());
drop policy if exists post_comments_delete on public.post_comments;
create policy post_comments_delete on public.post_comments for delete using (author_id=auth.uid() or public.is_admin());
alter table public.post_likes enable row level security;
drop policy if exists post_likes_select on public.post_likes;
create policy post_likes_select on public.post_likes for select using (auth.uid() is not null);
drop policy if exists post_likes_insert on public.post_likes;
create policy post_likes_insert on public.post_likes for insert with check (user_id=auth.uid());
drop policy if exists post_likes_update on public.post_likes;
create policy post_likes_update on public.post_likes for update using (user_id=auth.uid()) with check (user_id=auth.uid());
drop policy if exists post_likes_delete on public.post_likes;
create policy post_likes_delete on public.post_likes for delete using (user_id=auth.uid());
alter table public.stories enable row level security;
drop policy if exists stories_select on public.stories;
create policy stories_select on public.stories for select using (expires_at > now() or author_id=auth.uid() or public.is_staff());
drop policy if exists stories_insert on public.stories;
create policy stories_insert on public.stories for insert with check (author_id=auth.uid());
drop policy if exists stories_update on public.stories;
create policy stories_update on public.stories for update using (author_id=auth.uid() or public.is_staff()) with check (author_id=auth.uid() or public.is_staff());
drop policy if exists stories_delete on public.stories;
create policy stories_delete on public.stories for delete using (author_id=auth.uid() or public.is_admin());
alter table public.payment_methods enable row level security;
drop policy if exists payment_methods_select on public.payment_methods;
create policy payment_methods_select on public.payment_methods for select using (is_active or public.is_admin());
drop policy if exists payment_methods_insert on public.payment_methods;
create policy payment_methods_insert on public.payment_methods for insert with check (public.is_admin());
drop policy if exists payment_methods_update on public.payment_methods;
create policy payment_methods_update on public.payment_methods for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists payment_methods_delete on public.payment_methods;
create policy payment_methods_delete on public.payment_methods for delete using (public.is_admin());
alter table public.plans enable row level security;
drop policy if exists plans_select on public.plans;
create policy plans_select on public.plans for select using (is_active or public.is_admin());
drop policy if exists plans_insert on public.plans;
create policy plans_insert on public.plans for insert with check (public.is_admin());
drop policy if exists plans_update on public.plans;
create policy plans_update on public.plans for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists plans_delete on public.plans;
create policy plans_delete on public.plans for delete using (public.is_admin());
alter table public.subscriptions enable row level security;
drop policy if exists subscriptions_select on public.subscriptions;
create policy subscriptions_select on public.subscriptions for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists subscriptions_insert on public.subscriptions;
create policy subscriptions_insert on public.subscriptions for insert with check (user_id=auth.uid());
drop policy if exists subscriptions_update on public.subscriptions;
create policy subscriptions_update on public.subscriptions for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists subscriptions_delete on public.subscriptions;
create policy subscriptions_delete on public.subscriptions for delete using (public.is_admin());
alter table public.payments enable row level security;
drop policy if exists payments_select on public.payments;
create policy payments_select on public.payments for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists payments_insert on public.payments;
create policy payments_insert on public.payments for insert with check (user_id=auth.uid());
drop policy if exists payments_update on public.payments;
create policy payments_update on public.payments for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists payments_delete on public.payments;
create policy payments_delete on public.payments for delete using (public.is_admin());
alter table public.donation_categories enable row level security;
drop policy if exists donation_categories_select on public.donation_categories;
create policy donation_categories_select on public.donation_categories for select using (is_active or public.is_admin());
drop policy if exists donation_categories_insert on public.donation_categories;
create policy donation_categories_insert on public.donation_categories for insert with check (public.is_admin());
drop policy if exists donation_categories_update on public.donation_categories;
create policy donation_categories_update on public.donation_categories for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists donation_categories_delete on public.donation_categories;
create policy donation_categories_delete on public.donation_categories for delete using (public.is_admin());
alter table public.donations enable row level security;
drop policy if exists donations_select on public.donations;
create policy donations_select on public.donations for select using (donor_id=auth.uid() or public.is_staff() or (status='verified' and not is_anonymous));
drop policy if exists donations_insert on public.donations;
create policy donations_insert on public.donations for insert with check (donor_id=auth.uid() or donor_id is null);
drop policy if exists donations_update on public.donations;
create policy donations_update on public.donations for update using (public.is_staff()) with check (public.is_staff());
drop policy if exists donations_delete on public.donations;
create policy donations_delete on public.donations for delete using (public.is_admin());
alter table public.usage_events enable row level security;
drop policy if exists usage_events_select on public.usage_events;
create policy usage_events_select on public.usage_events for select using (public.is_staff());
drop policy if exists usage_events_insert on public.usage_events;
create policy usage_events_insert on public.usage_events for insert with check (user_id=auth.uid() or user_id is null);
drop policy if exists usage_events_update on public.usage_events;
create policy usage_events_update on public.usage_events for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists usage_events_delete on public.usage_events;
create policy usage_events_delete on public.usage_events for delete using (public.is_admin());

-- ============================================================
-- Storage buckets (create in Dashboard > Storage, or uncomment):
--   images    (public)  : profile/product/post/course images
--   documents (private) : certificates and sensitive documents
-- Uncommenting the two inserts below also works in SQL Editor.
-- insert into storage.buckets (id, name, public)
--   values ('images','images',true) on conflict (id) do nothing;
-- insert into storage.buckets (id, name, public)
--   values ('documents','documents',false) on conflict (id) do nothing;
-- Then add storage policies: public read on images; authenticated
-- users may upload only into a folder named with their own user id.
-- ============================================================

-- ============================================================
-- Seed: static reference data ONLY (no demo users/content).
-- Payment methods stay INACTIVE with empty account numbers until
-- the owner fills real details in the dashboard.
-- ============================================================
insert into public.payment_methods (name, is_active) values
  ('bKash', false), ('Nagad', false), ('Bank', false)
on conflict (name) do nothing;

insert into public.donation_categories (name) values
  ('Emergency Relief'), ('Education'), ('Health'), ('Food'), ('General')
on conflict (name) do nothing;

insert into public.product_categories (name, sort_order) values
  ('Electronics',1), ('Clothing',2), ('Food',3), ('Home & Living',4),
  ('Services',5), ('Other',6)
on conflict (name) do nothing;

insert into public.plans (name, price, duration_days) values
  ('Free', 0, 36500)
on conflict (name) do nothing;

-- Camp list (33 camps / 207 blocks) is NOT seeded here: add the real
-- names in Table Editor > camps, or ask for a seed file with them.
-- After signing up in the app, make yourself admin in Table Editor:
--   profiles > your row > role = 'admin'

-- =====================================================================
-- DSL Apps — SECURITY HARDENING + INTEGRATION LAYER
-- Adapted (not copied) from 001_dsl_schema.sql onto the PRIMARY schema
-- (schema.sql (1)): append-only audit, server-side payment review,
-- monthly usage limits, profile guard, private proof storage,
-- granular admin permissions. No dsl_ tables, no duplicate modules.
-- Idempotent and non-destructive: no DROP TABLE, no data deletion.
-- Safe on a fresh project (after primary tables) and on an existing
-- database that already ran the primary schema.
-- =====================================================================

-- ---------- 1. Profile extensions (private fields + balance) ----------
alter table public.profiles add column if not exists balance numeric(12,2) not null default 0;
alter table public.profiles add column if not exists address text;
alter table public.profiles add column if not exists email text;
alter table public.profiles add column if not exists gender text;
alter table public.profiles add column if not exists preferred_language text not null default 'en';
alter table public.profiles add column if not exists camp_block_id uuid;
do $$ begin
  alter table public.profiles add constraint profiles_balance_nonneg check (balance >= 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.profiles add constraint profiles_gender_check
    check (gender is null or gender in ('male','female','other'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.profiles add constraint profiles_language_check
    check (preferred_language in ('en','bn','ur','my'));
exception when duplicate_object then null; end $$;
create unique index if not exists profiles_phone_uq
  on public.profiles(phone) where phone is not null and phone <> '';
create unique index if not exists profiles_email_uq
  on public.profiles(lower(email)) where email is not null and email <> '';

-- ---------- 2. Granular admin permissions ----------
-- profiles.role stays: user / volunteer / moderator / admin.
-- 'admin' = full control. Extra powers are granted per-person here,
-- so a moderator does NOT automatically get finance/emergency rights.
create table if not exists public.admin_permissions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  permission text not null check (permission in
    ('finance','moderation','support','content','emergency','super_admin')),
  granted_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, permission)
);
create index if not exists idx_admin_permissions_user on public.admin_permissions(user_id);

create or replace function public.has_permission(p_permission text)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or exists (
    select 1 from public.admin_permissions ap
    join public.profiles pr on pr.id = ap.user_id
    where ap.user_id = (select auth.uid()) and pr.is_active
      and (ap.permission = p_permission or ap.permission = 'super_admin')
  );
$$;
create or replace function public.is_finance()
returns boolean language sql stable security definer set search_path = public as $$
  select public.has_permission('finance');
$$;
create or replace function public.is_moderator()
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or public.has_permission('moderation') or exists (
    select 1 from public.profiles
    where id = (select auth.uid()) and role = 'moderator' and is_active);
$$;
-- Content staff = admin or moderator (NOT finance). Replaces broad
-- is_staff() on sensitive tables; is_staff() itself is kept for
-- frontend/backward compatibility but no longer guards money/safety.
create or replace function public.is_content_staff()
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_moderator() or public.has_permission('content');
$$;
create or replace function public.is_emergency_staff()
returns boolean language sql stable security definer set search_path = public as $$
  select public.has_permission('emergency');
$$;
create or replace function public.is_active_user()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles
                 where id = (select auth.uid()) and is_active);
$$;

-- ---------- 3. Append-only audit log ----------
-- Nobody may insert/update/delete directly (not even admins via API).
-- Rows are written only by SECURITY DEFINER functions/triggers below.
revoke insert, update, delete on public.audit_log from anon, authenticated;
drop policy if exists audit_log_select on public.audit_log;
create policy audit_log_select on public.audit_log for select
  using (public.is_admin());
drop policy if exists audit_log_insert on public.audit_log;
drop policy if exists audit_log_update on public.audit_log;
drop policy if exists audit_log_delete on public.audit_log;
create index if not exists idx_audit_created on public.audit_log(created_at desc, id desc);
create index if not exists idx_audit_actor on public.audit_log(actor_id, created_at desc);

create or replace function public.audit_write(
  p_action text, p_entity text default null,
  p_entity_id text default null, p_details jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  -- Only privileged callers may write audit entries through the API.
  -- Internal definer functions owned by postgres also pass because
  -- they run with the function owner's rights and call this directly
  -- after their own authorization checks; direct API callers are
  -- checked here. auth.uid() is null only for server/SQL-editor runs.
  if (select auth.uid()) is not null
     and not (public.is_admin() or public.is_finance()) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  insert into public.audit_log(actor_id, action, entity, entity_id, details)
  values ((select auth.uid()), left(p_action, 100), p_entity, p_entity_id,
          coalesce(p_details, '{}'::jsonb));
end $$;

-- ---------- 4. Profile guard: role / is_active / balance ----------
-- Fixes: (a) INSERT with role='admin' (old insert policy only checked
-- id = auth.uid()); (b) self-reactivation; (c) balance tampering.
create or replace function public.guard_profile_insert()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select auth.uid()) is not null and not public.is_admin() then
    new.role := 'user';
    new.is_active := true;
    new.balance := 0;
  end if;
  return new;
end $$;
drop trigger if exists guard_profile_insert on public.profiles;
create trigger guard_profile_insert before insert on public.profiles
  for each row execute function public.guard_profile_insert();

create or replace function public.guard_profile_role()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select auth.uid()) is null then return new; end if; -- server / SQL editor
  if not public.is_admin() then
    if new.role is distinct from old.role then
      raise exception 'Only an admin can change roles' using errcode = '42501';
    end if;
    if new.is_active is distinct from old.is_active then
      raise exception 'Only an admin can change account status' using errcode = '42501';
    end if;
    if new.balance is distinct from old.balance and not public.is_finance() then
      raise exception 'Balance changes require finance permission' using errcode = '42501';
    end if;
    new.id := old.id;
  end if;
  if new.balance is distinct from old.balance
     or new.role is distinct from old.role
     or new.is_active is distinct from old.is_active then
    insert into public.audit_log(actor_id, action, entity, entity_id, details)
    values ((select auth.uid()), 'profile_privileged_change', 'profiles', old.id::text,
      jsonb_build_object('role', jsonb_build_array(old.role, new.role),
                         'is_active', jsonb_build_array(old.is_active, new.is_active),
                         'balance', jsonb_build_array(old.balance, new.balance)));
  end if;
  return new;
end $$;
drop trigger if exists guard_profile_role on public.profiles;
create trigger guard_profile_role before update on public.profiles
  for each row execute function public.guard_profile_role();

-- Private profile data: only self / admin / support may read full row.
-- Everyone else uses public_profiles (no phone/address/email/balance).
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select
  using (id = (select auth.uid()) or public.is_admin()
         or public.has_permission('support'));
drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert on public.profiles for insert
  with check (id = (select auth.uid()) and role = 'user'
              and is_active and balance = 0);
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update
  using (id = (select auth.uid()) or public.is_admin())
  with check (id = (select auth.uid()) or public.is_admin());

create or replace view public.public_profiles
with (security_invoker = false) as
  select id, full_name, avatar_url, camp_id, block, role, created_at
  from public.profiles where is_active;
revoke all on public.public_profiles from public;
grant select on public.public_profiles to anon, authenticated;

-- ---------- 5. Camp hierarchy: blocks, institutions ----------
create table if not exists public.camp_blocks (
  id uuid primary key default gen_random_uuid(),
  camp_id uuid not null references public.camps(id) on delete cascade,
  name text not null,               -- e.g. verified block name; not seeded
  sub_block text,                   -- optional sub-block label
  latitude double precision check (latitude is null or latitude between -90 and 90),
  longitude double precision check (longitude is null or longitude between -180 and 180),
  description text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (camp_id, name, sub_block)
);
create index if not exists idx_camp_blocks_camp on public.camp_blocks(camp_id, name);
do $$ begin
  alter table public.profiles add constraint profiles_camp_block_fk
    foreign key (camp_block_id) references public.camp_blocks(id) on delete set null;
exception when duplicate_object then null; end $$;

create table if not exists public.institution_categories (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name text not null,
  icon text,
  sort_order int not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
insert into public.institution_categories (slug, name, sort_order) values
  ('mosque','Mosque',1), ('madrasa','Madrasa',2), ('school','School',3),
  ('hospital_clinic','Hospital and Clinic',4), ('cic_office','CIC Office',5),
  ('police_station','Police Station',6),
  ('food_distribution','Food Distribution Centre',7),
  ('ngo_office','NGO Office',8), ('shop_business','Shops and Businesses',9),
  ('other','Other Important Places',10)
on conflict (slug) do nothing;

create table if not exists public.institutions (
  id uuid primary key default gen_random_uuid(),
  category_id uuid references public.institution_categories(id) on delete set null,
  camp_id uuid references public.camps(id) on delete set null,
  camp_block_id uuid references public.camp_blocks(id) on delete set null,
  name text not null,
  description text not null default '',
  address text,
  phone text,
  email text,
  website text,
  image_urls text[] not null default '{}',
  latitude double precision check (latitude is null or latitude between -90 and 90),
  longitude double precision check (longitude is null or longitude between -180 and 180),
  opening_hours text,
  status text not null default 'pending'
    check (status in ('pending','approved','rejected','hidden')),
  is_verified boolean not null default false,
  verified_by uuid references public.profiles(id) on delete set null,
  verified_at timestamptz,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists idx_institutions_camp on public.institutions(camp_id, status);
create index if not exists idx_institutions_category on public.institutions(category_id, status);
create index if not exists idx_institutions_block on public.institutions(camp_block_id);
-- places/institutions share the map; places gains block + approval links
alter table public.places add column if not exists camp_block_id uuid
  references public.camp_blocks(id) on delete set null;
alter table public.camps add column if not exists district text not null default 'Cox''s Bazar';
alter table public.camps add column if not exists image_url text;
do $$ begin
  alter table public.camps add constraint camps_lat_check
    check (latitude is null or latitude between -90 and 90);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.camps add constraint camps_lng_check
    check (longitude is null or longitude between -180 and 180);
exception when duplicate_object then null; end $$;

-- ---------- 6. Payments / subscriptions / donations (money safety) ----------
alter table public.plans add column if not exists limits jsonb
  not null default '{"apply":null,"jobpost":null,"post":null}'::jsonb;
alter table public.plans add column if not exists removes_ads boolean not null default true;
alter table public.payments add column if not exists code text;
alter table public.payments add column if not exists proof_path text; -- private bucket: payment-proofs/<uid>/...
alter table public.payments add column if not exists reject_note text;
alter table public.payments add column if not exists meta jsonb not null default '{}'::jsonb;
alter table public.payments add column if not exists plan_id uuid references public.plans(id) on delete set null;
alter table public.payments add column if not exists donation_category_id uuid
  references public.donation_categories(id) on delete set null;
create unique index if not exists payments_code_uq on public.payments(code) where code is not null;
create unique index if not exists payments_tx_uq
  on public.payments(method_id, transaction_id)
  where transaction_id is not null and transaction_id <> '' and status = 'verified';
do $$ begin
  alter table public.payments add constraint payments_amount_positive check (amount > 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.payments drop constraint if exists payments_purpose_check;
  alter table public.payments add constraint payments_purpose_check
    check (purpose in ('balance','subscription','course','order','donation','other'));
exception when others then null; end $$;
alter table public.subscriptions add column if not exists payment_id uuid
  references public.payments(id) on delete set null;
create unique index if not exists subscriptions_payment_uq
  on public.subscriptions(payment_id) where payment_id is not null;
create unique index if not exists donations_payment_uq
  on public.donations(payment_id) where payment_id is not null;
do $$ begin
  alter table public.donations add constraint donations_amount_positive check (amount > 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.plans add constraint plans_price_nonneg check (price >= 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.plans add constraint plans_duration_positive check (duration_days > 0);
exception when duplicate_object then null; end $$;

-- Direct writes to money tables are revoked. Users may only CLAIM a
-- pending payment; verification/activation happens in review_payment().
revoke update, delete on public.payments from anon, authenticated;
revoke insert, update, delete on public.subscriptions from anon, authenticated;
revoke insert, update, delete on public.donations from anon, authenticated;

drop policy if exists payments_select on public.payments;
create policy payments_select on public.payments for select
  using (user_id = (select auth.uid()) or public.is_finance());
drop policy if exists payments_insert on public.payments;
create policy payments_insert on public.payments for insert
  with check (user_id = (select auth.uid()) and status = 'pending'
              and verified_by is null and verified_at is null
              and (proof_path is null
                   or proof_path like (select auth.uid())::text || '/%')
              and public.is_active_user());
drop policy if exists payments_update on public.payments;
drop policy if exists payments_delete on public.payments;

drop policy if exists subscriptions_select on public.subscriptions;
create policy subscriptions_select on public.subscriptions for select
  using (user_id = (select auth.uid()) or public.is_finance());
drop policy if exists subscriptions_insert on public.subscriptions;
drop policy if exists subscriptions_update on public.subscriptions;
drop policy if exists subscriptions_delete on public.subscriptions;

drop policy if exists donations_select on public.donations;
create policy donations_select on public.donations for select
  using (donor_id = (select auth.uid()) or public.is_finance()
         or (status = 'verified' and not is_anonymous));
drop policy if exists donations_insert on public.donations;
drop policy if exists donations_update on public.donations;
drop policy if exists donations_delete on public.donations;
-- Public donation wall without donor identity/message leakage:
create or replace view public.public_donations
with (security_invoker = false) as
  select id, category_id, amount, currency, is_anonymous,
         case when is_anonymous then null else donor_id end as donor_id,
         created_at
  from public.donations where status = 'verified';
revoke all on public.public_donations from public;
grant select on public.public_donations to anon, authenticated;

-- Server-side payment review: finance permission (or admin) only.
-- Atomically: verify/reject, credit balance, activate/extend
-- subscription, record verified donation, notify user, audit.
create or replace function public.review_payment(
  p_payment_id uuid, p_decision text, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  p public.payments%rowtype;
  pl public.plans%rowtype;
  base timestamptz;
  sub_id uuid;
begin
  if not public.is_finance() then
    raise exception 'finance permission required' using errcode = '42501';
  end if;
  if p_decision not in ('verified','rejected') then
    raise exception 'decision must be verified or rejected';
  end if;
  select * into p from public.payments where id = p_payment_id for update;
  if not found then raise exception 'payment not found'; end if;
  if p.status <> 'pending' then
    raise exception 'payment already %', p.status;
  end if;
  -- A finance user may not verify their own payment (separation of duties),
  -- unless they are a full admin.
  if p.user_id = (select auth.uid()) and not public.is_admin() then
    raise exception 'you cannot review your own payment' using errcode = '42501';
  end if;

  if p_decision = 'verified' then
    if p.purpose = 'balance' then
      update public.profiles set balance = balance + p.amount where id = p.user_id;
    elsif p.purpose = 'subscription' then
      select * into pl from public.plans
       where id = coalesce(p.plan_id, nullif(p.reference_id,'')::uuid);
      if not found then raise exception 'plan not found for subscription payment'; end if;
      if p.amount < pl.price then
        raise exception 'amount % is below plan price %', p.amount, pl.price;
      end if;
      select coalesce(max(ends_at), now()) into base
        from public.subscriptions
       where user_id = p.user_id and status = 'active' and ends_at > now();
      insert into public.subscriptions(user_id, plan_id, status, starts_at, ends_at, payment_id)
      values (p.user_id, pl.id, 'active', base,
              base + make_interval(days => pl.duration_days), p.id)
      returning id into sub_id;
    elsif p.purpose = 'donation' then
      insert into public.donations(donor_id, category_id, payment_id, amount,
                                   currency, is_anonymous, message, status)
      values (p.user_id, p.donation_category_id, p.id, p.amount, p.currency,
              coalesce((p.meta->>'anon')::boolean, false), p.meta->>'note', 'verified')
      on conflict do nothing;
    end if;
  end if;

  update public.payments
     set status = p_decision,
         reject_note = case when p_decision = 'rejected' then p_note end,
         verified_by = (select auth.uid()), verified_at = now()
   where id = p.id;

  insert into public.notifications(user_id, title, body, link)
  values (p.user_id,
          case when p_decision = 'verified' then 'Payment verified'
               else 'Payment rejected' end,
          'Your payment of ' || p.amount || ' ' || p.currency || ' was ' || p_decision ||
          case when p_decision = 'rejected' and p_note is not null
               then '. Reason: ' || p_note else '.' end,
          '/payments');
  insert into public.audit_log(actor_id, action, entity, entity_id, details)
  values ((select auth.uid()), 'payment_' || p_decision, 'payments', p.id::text,
          jsonb_build_object('amount', p.amount, 'purpose', p.purpose,
                             'user_id', p.user_id, 'subscription_id', sub_id));
  return jsonb_build_object('payment_id', p.id, 'status', p_decision,
                            'subscription_id', sub_id);
end $$;

-- Finance-only manual subscription cancel/expire (audited).
create or replace function public.cancel_subscription(p_subscription_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_finance() then
    raise exception 'finance permission required' using errcode = '42501';
  end if;
  update public.subscriptions set status = 'cancelled', ends_at = least(coalesce(ends_at, now()), now())
   where id = p_subscription_id and status = 'active';
  if not found then raise exception 'active subscription not found'; end if;
  insert into public.audit_log(actor_id, action, entity, entity_id)
  values ((select auth.uid()), 'subscription_cancelled', 'subscriptions', p_subscription_id::text);
end $$;

-- ---------- 7. Monthly usage limits ----------
alter table public.usage_events add column if not exists kind text;
update public.usage_events set kind = event where kind is null;
create index if not exists idx_usage_user_kind
  on public.usage_events(user_id, kind, created_at desc);
revoke insert, update, delete on public.usage_events from anon, authenticated;
drop policy if exists usage_events_select on public.usage_events;
create policy usage_events_select on public.usage_events for select
  using (user_id = (select auth.uid()) or public.is_admin()
         or public.has_permission('support'));
drop policy if exists usage_events_insert on public.usage_events;
drop policy if exists usage_events_update on public.usage_events;
drop policy if exists usage_events_delete on public.usage_events;

insert into public.app_settings(key, value) values
  ('limits', '{"apply":3,"jobpost":2,"post":5}'::jsonb),
  ('payments', '{"open":true,"min_amount":10,"currency":"BDT","manual_verification":true}'::jsonb),
  ('languages', '{"default":"en","enabled":["en","bn","ur","my"]}'::jsonb)
on conflict (key) do nothing;

create or replace function public.record_usage(p_kind text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := (select auth.uid());
  lim int; used int; plan_limits jsonb;
begin
  if uid is null then raise exception 'login required' using errcode = '28000'; end if;
  if p_kind not in ('apply','jobpost','post') then raise exception 'unknown kind'; end if;
  if not public.is_active_user() then
    raise exception 'account is not active' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtext(uid::text || ':' || p_kind));
  select pl.limits into plan_limits
    from public.subscriptions s join public.plans pl on pl.id = s.plan_id
   where s.user_id = uid and s.status = 'active' and s.ends_at > now()
   order by s.ends_at desc limit 1;
  if found then
    lim := nullif(plan_limits ->> p_kind, '')::int;  -- null = unlimited
  else
    select nullif(value ->> p_kind, '')::int into lim
      from public.app_settings where key = 'limits';
    if lim is null then  -- fail closed if config row/key missing
      lim := case p_kind when 'apply' then 3 when 'jobpost' then 2 else 5 end;
    end if;
  end if;
  select count(*) into used from public.usage_events
   where user_id = uid and kind = p_kind
     and created_at >= (date_trunc('month', now() at time zone 'Asia/Dhaka')
                        at time zone 'Asia/Dhaka');
  if lim is not null and used >= lim then
    raise exception 'monthly limit reached (% of %)', used, lim using errcode = 'P0001';
  end if;
  insert into public.usage_events(user_id, event, kind) values (uid, p_kind, p_kind);
  return jsonb_build_object('used', used + 1, 'limit', lim);
end $$;

-- app_settings: only whitelisted public keys are world-readable.
alter table public.app_settings add column if not exists is_public boolean not null default false;
update public.app_settings set is_public = true
 where key in ('limits','payments','languages','brand','texts','flags');
drop policy if exists app_settings_select on public.app_settings;
create policy app_settings_select on public.app_settings for select
  using (is_public or public.is_admin());

-- ---------- 8. Languages & translations (en default, bn, ur RTL, my) ----------
create table if not exists public.languages (
  code text primary key check (code in ('en','bn','ur','my')),
  name text not null,
  native_name text not null,
  is_rtl boolean not null default false,
  is_default boolean not null default false,
  is_active boolean not null default true,
  sort_order int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
insert into public.languages(code, name, native_name, is_rtl, is_default, sort_order) values
  ('en','English','English',false,true,1),
  ('bn','Bengali','বাংলা',false,false,2),
  ('ur','Urdu','اردو',true,false,3),
  ('my','Burmese','မြန်မာ',false,false,4)
on conflict (code) do nothing;
create unique index if not exists languages_one_default
  on public.languages(is_default) where is_default;

create table if not exists public.translations (
  id uuid primary key default gen_random_uuid(),
  translation_key text not null,
  language_code text not null references public.languages(code) on delete cascade,
  value text not null,
  context text,
  updated_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (translation_key, language_code)
);
create index if not exists idx_translations_lang on public.translations(language_code, translation_key);

-- ---------- 9. Learning depth: lessons, materials, progress ----------
create table if not exists public.lessons (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses(id) on delete cascade,
  title text not null,
  body text not null default '',
  video_url text,
  sort_order int not null default 0,
  is_preview boolean not null default false,
  status text not null default 'draft' check (status in ('draft','published','archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists idx_lessons_course on public.lessons(course_id, sort_order);
create table if not exists public.course_materials (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses(id) on delete cascade,
  lesson_id uuid references public.lessons(id) on delete cascade,
  title text not null,
  file_path text not null,          -- private-documents bucket path
  file_type text,
  sort_order int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists idx_materials_course on public.course_materials(course_id, sort_order);
create table if not exists public.learning_progress (
  user_id uuid not null references public.profiles(id) on delete cascade,
  lesson_id uuid not null references public.lessons(id) on delete cascade,
  course_id uuid not null references public.courses(id) on delete cascade,
  is_completed boolean not null default false,
  progress_percent int not null default 0 check (progress_percent between 0 and 100),
  last_position_seconds int not null default 0 check (last_position_seconds >= 0),
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, lesson_id)
);
create index if not exists idx_progress_user_course on public.learning_progress(user_id, course_id);

-- ---------- 10. Social depth: shares, moderation, messaging ----------
create table if not exists public.post_shares (
  post_id uuid not null references public.social_posts(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);
create table if not exists public.moderation_actions (
  id uuid primary key default gen_random_uuid(),
  moderator_id uuid not null references public.profiles(id) on delete set null,
  target_type text not null check (target_type in
    ('post','comment','product','job','user','story','group','other')),
  target_id text not null,
  action text not null check (action in
    ('hide','remove','restore','warn','suspend','approve','reject','dismiss_report')),
  reason text,
  report_id uuid references public.reports(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists idx_moderation_target on public.moderation_actions(target_type, target_id, created_at desc);
create index if not exists idx_moderation_moderator on public.moderation_actions(moderator_id, created_at desc);

create table if not exists public.conversations (
  id uuid primary key default gen_random_uuid(),
  is_group boolean not null default false,
  title text,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.conversation_participants (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('member','admin')),
  last_read_at timestamptz,
  joined_at timestamptz not null default now(),
  primary key (conversation_id, user_id)
);
create index if not exists idx_conv_participants_user on public.conversation_participants(user_id);
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  body text not null default '',
  attachment_path text,             -- private-documents bucket path
  status text not null default 'sent' check (status in ('sent','hidden','removed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (body <> '' or attachment_path is not null)
);
create index if not exists idx_messages_conv on public.messages(conversation_id, created_at desc, id desc);
create or replace function public.is_conversation_admin(p_conversation uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.conversation_participants
                 where conversation_id = p_conversation
                   and user_id = (select auth.uid()) and role = 'admin');
$$;
create or replace function public.is_conversation_member(p_conversation uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.conversation_participants
                 where conversation_id = p_conversation
                   and user_id = (select auth.uid()));
$$;

-- ---------- 11. Devices, job alerts, ad metrics, media registry ----------
create table if not exists public.user_devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  platform text not null check (platform in ('android','ios','web')),
  push_token text not null,
  device_name text,
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique (user_id, push_token)
);
create index if not exists idx_user_devices_user on public.user_devices(user_id);
create table if not exists public.job_alerts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  keyword text,
  camp_id uuid references public.camps(id) on delete set null,
  job_type text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists idx_job_alerts_user on public.job_alerts(user_id, is_active);
-- promotions are covered by existing ads + plans; only metrics are new.
create table if not exists public.ad_impressions (
  id bigint generated always as identity primary key,
  ad_id uuid not null references public.ads(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete set null,
  event text not null default 'impression' check (event in ('impression','click')),
  created_at timestamptz not null default now()
);
create index if not exists idx_ad_impressions_ad on public.ad_impressions(ad_id, event, created_at desc);
create table if not exists public.media_files (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid references public.profiles(id) on delete set null,
  bucket_id text not null,
  path text not null,
  mime_type text,
  size_bytes bigint check (size_bytes is null or size_bytes >= 0),
  entity text,
  entity_id text,
  is_public boolean not null default false,
  created_at timestamptz not null default now(),
  unique (bucket_id, path)
);
create index if not exists idx_media_owner on public.media_files(owner_id, created_at desc);
create table if not exists public.notice_reads (
  user_id uuid not null references public.profiles(id) on delete cascade,
  notice_id uuid not null references public.notices(id) on delete cascade,
  read_at timestamptz not null default now(),
  primary key (user_id, notice_id)
);
-- Targeted notices (from first file): null target = everyone.
alter table public.notices add column if not exists target_user_id uuid
  references public.profiles(id) on delete cascade;
alter table public.emergency_reports add column if not exists attachment_path text;
alter table public.help_requests add column if not exists attachment_path text;
alter table public.missing_children add column if not exists camp_block_id uuid
  references public.camp_blocks(id) on delete set null;
alter table public.emergency_reports add column if not exists camp_block_id uuid
  references public.camp_blocks(id) on delete set null;

-- ---------- 12. RLS for new tables ----------
do $$ declare t text; begin
  foreach t in array array['admin_permissions','camp_blocks','institution_categories',
    'institutions','languages','translations','lessons','course_materials',
    'learning_progress','post_shares','moderation_actions','conversations',
    'conversation_participants','messages','user_devices','job_alerts',
    'ad_impressions','media_files','notice_reads']
  loop execute format('alter table public.%I enable row level security', t); end loop;
end $$;

drop policy if exists admin_permissions_select on public.admin_permissions;
create policy admin_permissions_select on public.admin_permissions for select
  using (user_id = (select auth.uid()) or public.is_admin());
drop policy if exists admin_permissions_write on public.admin_permissions;
create policy admin_permissions_write on public.admin_permissions for all
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists camp_blocks_select on public.camp_blocks;
create policy camp_blocks_select on public.camp_blocks for select using (true);
drop policy if exists camp_blocks_write on public.camp_blocks;
create policy camp_blocks_write on public.camp_blocks for all
  using (public.is_admin() or public.has_permission('content'))
  with check (public.is_admin() or public.has_permission('content'));

drop policy if exists institution_categories_select on public.institution_categories;
create policy institution_categories_select on public.institution_categories
  for select using (is_active or public.is_content_staff());
drop policy if exists institution_categories_write on public.institution_categories;
create policy institution_categories_write on public.institution_categories for all
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists institutions_select on public.institutions;
create policy institutions_select on public.institutions for select
  using (status = 'approved' or created_by = (select auth.uid())
         or public.is_content_staff());
drop policy if exists institutions_insert on public.institutions;
create policy institutions_insert on public.institutions for insert
  with check ((created_by = (select auth.uid()) and status = 'pending'
               and not is_verified and public.is_active_user())
              or public.is_content_staff());
drop policy if exists institutions_update on public.institutions;
create policy institutions_update on public.institutions for update
  using (public.is_content_staff()
         or (created_by = (select auth.uid()) and status = 'pending'))
  with check (public.is_content_staff()
         or (created_by = (select auth.uid()) and status = 'pending'
             and not is_verified));
drop policy if exists institutions_delete on public.institutions;
create policy institutions_delete on public.institutions for delete
  using (public.is_admin());

drop policy if exists languages_select on public.languages;
create policy languages_select on public.languages for select using (true);
drop policy if exists languages_write on public.languages;
create policy languages_write on public.languages for all
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists translations_select on public.translations;
create policy translations_select on public.translations for select using (true);
drop policy if exists translations_write on public.translations;
create policy translations_write on public.translations for all
  using (public.is_admin() or public.has_permission('content'))
  with check (public.is_admin() or public.has_permission('content'));

drop policy if exists lessons_select on public.lessons;
create policy lessons_select on public.lessons for select
  using (is_preview and status = 'published'
         or public.is_content_staff()
         or exists (select 1 from public.enrollments e
                     where e.course_id = lessons.course_id
                       and e.user_id = (select auth.uid())
                       and e.status in ('active','completed'))
         or exists (select 1 from public.courses c
                     where c.id = lessons.course_id
                       and c.instructor_id = (select auth.uid())));
drop policy if exists lessons_write on public.lessons;
create policy lessons_write on public.lessons for all
  using (public.is_content_staff()
         or exists (select 1 from public.courses c where c.id = lessons.course_id
                     and c.instructor_id = (select auth.uid())))
  with check (public.is_content_staff()
         or exists (select 1 from public.courses c where c.id = lessons.course_id
                     and c.instructor_id = (select auth.uid())));
drop policy if exists course_materials_select on public.course_materials;
create policy course_materials_select on public.course_materials for select
  using (public.is_content_staff()
         or exists (select 1 from public.enrollments e
                     where e.course_id = course_materials.course_id
                       and e.user_id = (select auth.uid())
                       and e.status in ('active','completed'))
         or exists (select 1 from public.courses c
                     where c.id = course_materials.course_id
                       and c.instructor_id = (select auth.uid())));
drop policy if exists course_materials_write on public.course_materials;
create policy course_materials_write on public.course_materials for all
  using (public.is_content_staff()
         or exists (select 1 from public.courses c
                     where c.id = course_materials.course_id
                       and c.instructor_id = (select auth.uid())))
  with check (public.is_content_staff()
         or exists (select 1 from public.courses c
                     where c.id = course_materials.course_id
                       and c.instructor_id = (select auth.uid())));
drop policy if exists learning_progress_own on public.learning_progress;
create policy learning_progress_own on public.learning_progress for all
  using (user_id = (select auth.uid()) or public.is_admin())
  with check (user_id = (select auth.uid()) or public.is_admin());

drop policy if exists post_shares_select on public.post_shares;
create policy post_shares_select on public.post_shares for select
  using ((select auth.uid()) is not null);
drop policy if exists post_shares_insert on public.post_shares;
create policy post_shares_insert on public.post_shares for insert
  with check (user_id = (select auth.uid()) and public.is_active_user());
drop policy if exists post_shares_delete on public.post_shares;
create policy post_shares_delete on public.post_shares for delete
  using (user_id = (select auth.uid()));

revoke update, delete on public.moderation_actions from anon, authenticated;
drop policy if exists moderation_actions_select on public.moderation_actions;
create policy moderation_actions_select on public.moderation_actions for select
  using (public.is_moderator());
drop policy if exists moderation_actions_insert on public.moderation_actions;
create policy moderation_actions_insert on public.moderation_actions for insert
  with check (moderator_id = (select auth.uid()) and public.is_moderator());

drop policy if exists conversations_select on public.conversations;
create policy conversations_select on public.conversations for select
  using (public.is_conversation_member(id) or public.is_admin());
drop policy if exists conversations_insert on public.conversations;
create policy conversations_insert on public.conversations for insert
  with check (created_by = (select auth.uid()) and public.is_active_user());
drop policy if exists conversations_update on public.conversations;
create policy conversations_update on public.conversations for update
  using (public.is_conversation_member(id) or public.is_admin())
  with check (public.is_conversation_member(id) or public.is_admin());
drop policy if exists conversation_participants_select on public.conversation_participants;
create policy conversation_participants_select on public.conversation_participants
  for select using (public.is_conversation_member(conversation_id)
                    or user_id = (select auth.uid()) or public.is_admin());
drop policy if exists conversation_participants_insert on public.conversation_participants;
create policy conversation_participants_insert on public.conversation_participants
  for insert with check (
    -- creator adds first participants; group admins add later; self-join
    -- only into a conversation you created (no joining strangers' chats)
    public.is_admin()
    or exists (select 1 from public.conversations c
                where c.id = conversation_id
                  and c.created_by = (select auth.uid()))
    or public.is_conversation_admin(conversation_id));
drop policy if exists conversation_participants_update on public.conversation_participants;
create policy conversation_participants_update on public.conversation_participants
  for update using (user_id = (select auth.uid()) or public.is_admin())
  with check (user_id = (select auth.uid()) or public.is_admin());
drop policy if exists conversation_participants_delete on public.conversation_participants;
create policy conversation_participants_delete on public.conversation_participants
  for delete using (user_id = (select auth.uid()) or public.is_admin());
-- participant role escalation guard (self-promote to group admin)
create or replace function public.guard_participant_role()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.role is distinct from old.role
     and (select auth.uid()) is not null and not public.is_admin()
     and not exists (select 1 from public.conversation_participants cp
                      where cp.conversation_id = old.conversation_id
                        and cp.user_id = (select auth.uid()) and cp.role = 'admin') then
    raise exception 'only a conversation admin can change roles' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists guard_participant_role on public.conversation_participants;
create trigger guard_participant_role before update on public.conversation_participants
  for each row execute function public.guard_participant_role();

drop policy if exists messages_select on public.messages;
create policy messages_select on public.messages for select
  using ((public.is_conversation_member(conversation_id) and status = 'sent')
         or sender_id = (select auth.uid()) or public.is_moderator());
drop policy if exists messages_insert on public.messages;
create policy messages_insert on public.messages for insert
  with check (sender_id = (select auth.uid()) and status = 'sent'
              and public.is_active_user()
              and public.is_conversation_member(conversation_id));
drop policy if exists messages_update on public.messages;
create policy messages_update on public.messages for update
  using (sender_id = (select auth.uid()) or public.is_moderator())
  with check (sender_id = (select auth.uid()) or public.is_moderator());
drop policy if exists messages_delete on public.messages;
create policy messages_delete on public.messages for delete
  using (sender_id = (select auth.uid()) or public.is_admin());

drop policy if exists user_devices_own on public.user_devices;
create policy user_devices_own on public.user_devices for all
  using (user_id = (select auth.uid()) or public.is_admin())
  with check (user_id = (select auth.uid()) or public.is_admin());
drop policy if exists job_alerts_own on public.job_alerts;
create policy job_alerts_own on public.job_alerts for all
  using (user_id = (select auth.uid()) or public.is_admin())
  with check (user_id = (select auth.uid()) or public.is_admin());
drop policy if exists ad_impressions_insert on public.ad_impressions;
create policy ad_impressions_insert on public.ad_impressions for insert
  with check (user_id is null or user_id = (select auth.uid()));
drop policy if exists ad_impressions_select on public.ad_impressions;
create policy ad_impressions_select on public.ad_impressions for select
  using (public.is_admin() or public.has_permission('content'));
drop policy if exists media_files_select on public.media_files;
create policy media_files_select on public.media_files for select
  using (is_public or owner_id = (select auth.uid()) or public.is_admin()
         or (bucket_id = 'payment-proofs' and public.is_finance())
         or (bucket_id = 'emergency-attachments' and public.is_emergency_staff()));
drop policy if exists media_files_insert on public.media_files;
create policy media_files_insert on public.media_files for insert
  with check (owner_id = (select auth.uid()) or public.is_admin());
drop policy if exists media_files_update on public.media_files;
create policy media_files_update on public.media_files for update
  using (owner_id = (select auth.uid()) or public.is_admin())
  with check (owner_id = (select auth.uid()) or public.is_admin());
drop policy if exists media_files_delete on public.media_files;
create policy media_files_delete on public.media_files for delete
  using (owner_id = (select auth.uid()) or public.is_admin());
drop policy if exists notice_reads_own on public.notice_reads;
create policy notice_reads_own on public.notice_reads for all
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- ---------- 13. Fix insert-bypass & self-approval on existing tables ----------
-- Principle: INSERT policies pin privileged status fields; owners may
-- edit content but may not approve/accept/verify their own rows.

-- notices: published + targeted; staff publish, admin deletes
drop policy if exists notices_select on public.notices;
create policy notices_select on public.notices for select
  using ((status = 'published'
          and (published_at is null or published_at <= now())
          and (target_user_id is null or target_user_id = (select auth.uid())))
         or public.is_content_staff());
drop policy if exists notices_insert on public.notices;
create policy notices_insert on public.notices for insert
  with check (public.is_content_staff());
drop policy if exists notices_update on public.notices;
create policy notices_update on public.notices for update
  using (public.is_content_staff()) with check (public.is_content_staff());

-- notifications: staff/support send; owner may only mark read
-- (column guard below stops rewriting title/body/link).
drop policy if exists notifications_insert on public.notifications;
create policy notifications_insert on public.notifications for insert
  with check (public.is_admin() or public.has_permission('support')
              or public.is_content_staff());
create or replace function public.guard_notification_update()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select auth.uid()) is not null and not public.is_admin()
     and old.user_id = (select auth.uid()) then
    new.title := old.title; new.body := old.body; new.link := old.link;
    new.user_id := old.user_id;
  end if;
  return new;
end $$;
drop trigger if exists guard_notification_update on public.notifications;
create trigger guard_notification_update before update on public.notifications
  for each row execute function public.guard_notification_update();

-- jobs / products / courses / places: owner creates as pending/draft
drop policy if exists jobs_insert on public.jobs;
create policy jobs_insert on public.jobs for insert
  with check ((employer_id = (select auth.uid()) and status = 'pending'
               and public.is_active_user()) or public.is_content_staff());
drop policy if exists jobs_update on public.jobs;
create policy jobs_update on public.jobs for update
  using (employer_id = (select auth.uid()) or public.is_content_staff())
  with check (public.is_content_staff()
              or (employer_id = (select auth.uid())
                  and status in ('pending','closed')));
drop policy if exists products_insert on public.products;
create policy products_insert on public.products for insert
  with check ((seller_id = (select auth.uid()) and status = 'pending'
               and public.is_active_user()) or public.is_content_staff());
drop policy if exists products_update on public.products;
create policy products_update on public.products for update
  using (seller_id = (select auth.uid()) or public.is_content_staff())
  with check (public.is_content_staff()
              or (seller_id = (select auth.uid())
                  and status in ('pending','sold','hidden')));
drop policy if exists courses_insert on public.courses;
create policy courses_insert on public.courses for insert
  with check ((instructor_id = (select auth.uid()) and status = 'draft'
               and public.is_active_user()) or public.is_content_staff());
drop policy if exists courses_update on public.courses;
create policy courses_update on public.courses for update
  using (instructor_id = (select auth.uid()) or public.is_content_staff())
  with check (public.is_content_staff()
              or (instructor_id = (select auth.uid())
                  and status in ('draft','archived')));
drop policy if exists places_insert on public.places;
create policy places_insert on public.places for insert
  with check ((created_by = (select auth.uid()) and status = 'pending'
               and category <> 'home' and public.is_active_user())
              or public.is_content_staff());
drop policy if exists places_update on public.places;
create policy places_update on public.places for update
  using (created_by = (select auth.uid()) or public.is_content_staff())
  with check (public.is_content_staff()
              or (created_by = (select auth.uid()) and status = 'pending'));
drop policy if exists places_select on public.places;
create policy places_select on public.places for select
  using ((status = 'active' and category <> 'home')
         or created_by = (select auth.uid()) or public.is_content_staff());

-- job applications: applicant applies/withdraws; employer/staff decide
drop policy if exists job_applications_insert on public.job_applications;
create policy job_applications_insert on public.job_applications for insert
  with check (applicant_id = (select auth.uid()) and status = 'applied'
              and public.is_active_user());
drop policy if exists job_applications_update on public.job_applications;
create policy job_applications_update on public.job_applications for update
  using (applicant_id = (select auth.uid()) or public.is_content_staff()
         or exists (select 1 from public.jobs j where j.id = job_id
                     and j.employer_id = (select auth.uid())))
  with check (public.is_content_staff()
         or exists (select 1 from public.jobs j where j.id = job_id
                     and j.employer_id = (select auth.uid()))
         or (applicant_id = (select auth.uid())
             and status in ('applied','withdrawn')));

-- enrollments: self-enroll at 0%; completion only staff/system
drop policy if exists enrollments_insert on public.enrollments;
create policy enrollments_insert on public.enrollments for insert
  with check (user_id = (select auth.uid()) and progress = 0
              and status = 'active' and completed_at is null
              and public.is_active_user()
              and exists (select 1 from public.courses c
                           where c.id = course_id and c.status = 'published'
                             and (c.price = 0 or public.is_admin())));
drop policy if exists enrollments_update on public.enrollments;
create policy enrollments_update on public.enrollments for update
  using (user_id = (select auth.uid()) or public.is_content_staff())
  with check (public.is_content_staff()
              or (user_id = (select auth.uid())
                  and status in ('active','dropped') and progress < 100));
create unique index if not exists certificates_enrollment_uq
  on public.certificates(enrollment_id);

-- orders: buyer places; price/seller derived by trigger from product
create or replace function public.guard_order_insert()
returns trigger language plpgsql security definer set search_path = public as $$
declare prod public.products%rowtype;
begin
  if (select auth.uid()) is not null and not public.is_admin() then
    select * into prod from public.products where id = new.product_id;
    if not found or prod.status <> 'active' then
      raise exception 'product is not available';
    end if;
    new.seller_id := prod.seller_id;
    new.total_amount := prod.price * new.quantity;
    new.currency := prod.currency;
    new.status := 'placed';
  end if;
  return new;
end $$;
drop trigger if exists guard_order_insert on public.orders;
create trigger guard_order_insert before insert on public.orders
  for each row execute function public.guard_order_insert();
drop policy if exists orders_insert on public.orders;
create policy orders_insert on public.orders for insert
  with check (buyer_id = (select auth.uid()) and status = 'placed'
              and public.is_active_user());
drop policy if exists orders_update on public.orders;
create policy orders_update on public.orders for update
  using (buyer_id = (select auth.uid()) or seller_id = (select auth.uid())
         or public.is_content_staff())
  with check (public.is_content_staff()
              or (seller_id = (select auth.uid())
                  and status in ('confirmed','delivered','cancelled'))
              or (buyer_id = (select auth.uid()) and status = 'cancelled'));

-- reports: reporter opens; staff resolve
drop policy if exists reports_insert on public.reports;
create policy reports_insert on public.reports for insert
  with check (reporter_id = (select auth.uid()) and status = 'open'
              and public.is_active_user());
drop policy if exists reports_update on public.reports;
create policy reports_update on public.reports for update
  using (public.is_moderator()) with check (public.is_moderator());

-- blood: donor opt-in stays; request starts open; phone via view only
drop policy if exists blood_requests_insert on public.blood_requests;
create policy blood_requests_insert on public.blood_requests for insert
  with check (requester_id = (select auth.uid()) and status = 'open'
              and public.is_active_user());
drop policy if exists blood_requests_update on public.blood_requests;
create policy blood_requests_update on public.blood_requests for update
  using (requester_id = (select auth.uid()) or public.is_content_staff()
         or public.is_emergency_staff())
  with check (requester_id = (select auth.uid()) or public.is_content_staff()
         or public.is_emergency_staff());
create or replace view public.public_blood_requests
with (security_invoker = false) as
  select id, blood_group, bags_needed, hospital, camp_id, needed_at, status, created_at
  from public.blood_requests where status = 'open';
revoke all on public.public_blood_requests from public;
grant select on public.public_blood_requests to anon, authenticated;
create or replace view public.public_blood_donors
with (security_invoker = false) as
  select id, blood_group, camp_id, is_available, last_donated_at
  from public.blood_donors where is_public and is_available;
revoke all on public.public_blood_donors from public;
grant select on public.public_blood_donors to anon, authenticated;
-- Base tables: no anon row access (phone stays private); logged-in
-- users see open requests / public donors only through views above,
-- plus own rows. Staff see all.
drop policy if exists blood_donors_select on public.blood_donors;
create policy blood_donors_select on public.blood_donors for select
  using (user_id = (select auth.uid()) or public.is_content_staff()
         or public.is_emergency_staff());
drop policy if exists blood_requests_select on public.blood_requests;
create policy blood_requests_select on public.blood_requests for select
  using (requester_id = (select auth.uid()) or public.is_content_staff()
         or public.is_emergency_staff());

-- emergency: reporter + emergency staff/admin only (moderator alone: no)
drop policy if exists emergency_reports_select on public.emergency_reports;
create policy emergency_reports_select on public.emergency_reports for select
  using (reporter_id = (select auth.uid()) or public.is_emergency_staff());
drop policy if exists emergency_reports_insert on public.emergency_reports;
create policy emergency_reports_insert on public.emergency_reports for insert
  with check (reporter_id = (select auth.uid()) and status = 'new'
              and public.is_active_user());
drop policy if exists emergency_reports_update on public.emergency_reports;
create policy emergency_reports_update on public.emergency_reports for update
  using (public.is_emergency_staff()) with check (public.is_emergency_staff());
alter table public.emergency_reports add column if not exists priority text
  not null default 'normal';
do $$ begin
  alter table public.emergency_reports add constraint emergency_priority_check
    check (priority in ('low','normal','high','critical'));
exception when duplicate_object then null; end $$;
alter table public.emergency_reports add column if not exists assigned_to uuid
  references public.profiles(id) on delete set null;
alter table public.emergency_reports add column if not exists resolved_at timestamptz;

-- help requests: requester + support/emergency/content staff
drop policy if exists help_requests_select on public.help_requests;
create policy help_requests_select on public.help_requests for select
  using (requester_id = (select auth.uid()) or public.is_content_staff()
         or public.has_permission('support') or public.is_emergency_staff());
drop policy if exists help_requests_insert on public.help_requests;
create policy help_requests_insert on public.help_requests for insert
  with check (requester_id = (select auth.uid()) and status = 'open'
              and public.is_active_user());
drop policy if exists help_requests_update on public.help_requests;
create policy help_requests_update on public.help_requests for update
  using (public.is_content_staff() or public.has_permission('support')
         or public.is_emergency_staff()
         or (requester_id = (select auth.uid()) and status = 'open'))
  with check (public.is_content_staff() or public.has_permission('support')
         or public.is_emergency_staff()
         or (requester_id = (select auth.uid()) and status = 'open'));

-- missing children: insert cannot self-publish; public via redacted view
drop policy if exists missing_children_insert on public.missing_children;
create policy missing_children_insert on public.missing_children for insert
  with check (reporter_id = (select auth.uid()) and not is_public
              and status = 'missing' and public.is_active_user());
drop policy if exists missing_children_select on public.missing_children;
create policy missing_children_select on public.missing_children for select
  using (reporter_id = (select auth.uid()) or public.is_content_staff()
         or public.is_emergency_staff());
drop policy if exists missing_children_update on public.missing_children;
create policy missing_children_update on public.missing_children for update
  using (reporter_id = (select auth.uid()) or public.is_content_staff()
         or public.is_emergency_staff())
  with check (public.is_content_staff() or public.is_emergency_staff()
              or (reporter_id = (select auth.uid()) and not is_public));
alter table public.missing_children add column if not exists approved_by uuid
  references public.profiles(id) on delete set null;
alter table public.missing_children add column if not exists approved_at timestamptz;
alter table public.missing_children add column if not exists found_at timestamptz;
create or replace function public.guard_missing_public()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select auth.uid()) is not null
     and not (public.is_content_staff() or public.is_emergency_staff()) then
    if tg_op = 'INSERT' then new.is_public := false; end if;
    if tg_op = 'UPDATE' and new.is_public is distinct from old.is_public then
      raise exception 'Only authorized staff can publish a missing-child post'
        using errcode = '42501';
    end if;
  end if;
  if tg_op = 'UPDATE' and new.is_public and not old.is_public then
    new.approved_by := (select auth.uid()); new.approved_at := now();
  end if;
  return new;
end $$;
drop trigger if exists guard_missing_public on public.missing_children;
create trigger guard_missing_public before insert or update on public.missing_children
  for each row execute function public.guard_missing_public();
create or replace view public.public_missing_children
with (security_invoker = false) as
  select id, child_name, age, gender, photo_url, last_seen_at,
         last_seen_place, camp_id, camp_block_id, description, status, created_at
  from public.missing_children where is_public and status = 'missing';
revoke all on public.public_missing_children from public;
grant select on public.public_missing_children to anon, authenticated;

-- volunteers: apply as applied; staff accept
drop policy if exists volunteers_insert on public.volunteers;
create policy volunteers_insert on public.volunteers for insert
  with check (user_id = (select auth.uid()) and status = 'applied'
              and public.is_active_user());
drop policy if exists volunteers_update on public.volunteers;
create policy volunteers_update on public.volunteers for update
  using (user_id = (select auth.uid()) or public.is_content_staff())
  with check (public.is_content_staff()
              or (user_id = (select auth.uid())
                  and status in ('applied','withdrawn')));

-- social: private-group posts/comments not public; no self-join as admin
create or replace function public.is_group_member(p_group uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.group_members
                 where group_id = p_group and user_id = (select auth.uid()));
$$;
create or replace function public.is_group_admin(p_group uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.group_members
                 where group_id = p_group and user_id = (select auth.uid())
                   and role = 'admin');
$$;
drop policy if exists group_members_insert on public.group_members;
create policy group_members_insert on public.group_members for insert
  with check (public.is_moderator()
              or (user_id = (select auth.uid()) and role = 'member'
                  and exists (select 1 from public.social_groups g
                               where g.id = group_id and not g.is_private))
              or exists (select 1 from public.social_groups g
                          where g.id = group_id
                            and g.created_by = (select auth.uid()))
              or public.is_group_admin(group_id));
drop policy if exists group_members_update on public.group_members;
create policy group_members_update on public.group_members for update
  using (public.is_moderator() or public.is_group_admin(group_id))
  with check (public.is_moderator() or public.is_group_admin(group_id));
drop policy if exists group_members_select on public.group_members;
create policy group_members_select on public.group_members for select
  using (user_id = (select auth.uid()) or public.is_moderator()
         or exists (select 1 from public.social_groups g
                     where g.id = group_id and not g.is_private)
         or public.is_group_member(group_id));
create or replace function public.can_read_post(p_post_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.social_posts p
    left join public.social_groups g on g.id = p.group_id
    where p.id = p_post_id
      and (p.author_id = (select auth.uid()) or public.is_moderator()
           or (p.status = 'published'
               and (p.group_id is null or not g.is_private
                    or exists (select 1 from public.group_members m
                                where m.group_id = p.group_id
                                  and m.user_id = (select auth.uid())))))));
$$;
drop policy if exists social_posts_select on public.social_posts;
create policy social_posts_select on public.social_posts for select
  using (public.can_read_post(id));
drop policy if exists social_posts_insert on public.social_posts;
create policy social_posts_insert on public.social_posts for insert
  with check (author_id = (select auth.uid()) and public.is_active_user()
              and status in ('pending','published')
              and (group_id is null or public.is_group_member(group_id)));
drop policy if exists social_posts_update on public.social_posts;
create policy social_posts_update on public.social_posts for update
  using (author_id = (select auth.uid()) or public.is_moderator())
  with check (public.is_moderator()
              or (author_id = (select auth.uid())
                  and status in ('pending','published','hidden')));
drop policy if exists post_comments_select on public.post_comments;
create policy post_comments_select on public.post_comments for select
  using (status = 'published' and public.can_read_post(post_id)
         or author_id = (select auth.uid()) or public.is_moderator());
drop policy if exists post_comments_insert on public.post_comments;
create policy post_comments_insert on public.post_comments for insert
  with check (author_id = (select auth.uid()) and status = 'published'
              and public.is_active_user() and public.can_read_post(post_id));
alter table public.post_comments add column if not exists parent_id uuid
  references public.post_comments(id) on delete cascade;
drop policy if exists stories_insert on public.stories;
create policy stories_insert on public.stories for insert
  with check (author_id = (select auth.uid()) and public.is_active_user()
              and expires_at <= now() + interval '48 hours');

-- live classes: meeting_url only for enrolled/instructor/staff
drop policy if exists live_classes_select on public.live_classes;
create policy live_classes_select on public.live_classes for select
  using (public.is_content_staff() or instructor_id = (select auth.uid())
         or course_id is null
         or exists (select 1 from public.enrollments e
                     where e.course_id = live_classes.course_id
                       and e.user_id = (select auth.uid())
                       and e.status in ('active','completed')));
create or replace view public.public_live_classes
with (security_invoker = false) as
  select id, course_id, title, starts_at, ends_at from public.live_classes
  where ends_at is null or ends_at > now();
revoke all on public.public_live_classes from public;
grant select on public.public_live_classes to anon, authenticated;

-- ads respect schedule window
drop policy if exists ads_select on public.ads;
create policy ads_select on public.ads for select
  using ((is_active and (starts_at is null or starts_at <= now())
          and (ends_at is null or ends_at >= now()))
         or public.is_content_staff());

-- social_groups select via definer helper (avoids RLS recursion cycle
-- social_groups <-> group_members)
drop policy if exists social_groups_select on public.social_groups;
create policy social_groups_select on public.social_groups for select
  using (not is_private or created_by = (select auth.uid())
         or public.is_moderator() or public.is_group_member(id));

-- ---------- 14. Storage buckets & policies ----------
-- Path convention everywhere: <bucket>/<user-uuid>/<file>
insert into storage.buckets (id, name, public) values
  ('public-media','public-media',true),
  ('images','images',true),
  ('payment-proofs','payment-proofs',false),
  ('private-documents','private-documents',false),
  ('emergency-attachments','emergency-attachments',false)
on conflict (id) do nothing;

-- public buckets: world read via public URL; owner-folder write;
-- content staff manage institution/map/social approved media.
drop policy if exists public_media_insert on storage.objects;
create policy public_media_insert on storage.objects for insert to authenticated
  with check (bucket_id in ('public-media','images')
              and (storage.foldername(name))[1] = (select auth.uid())::text
              and public.is_active_user());
drop policy if exists public_media_update on storage.objects;
create policy public_media_update on storage.objects for update to authenticated
  using (bucket_id in ('public-media','images')
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_content_staff()))
  with check (bucket_id in ('public-media','images')
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_content_staff()));
drop policy if exists public_media_delete on storage.objects;
create policy public_media_delete on storage.objects for delete to authenticated
  using (bucket_id in ('public-media','images')
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_content_staff()));

-- private payment proofs: owner + finance only. Never public.
drop policy if exists payment_proofs_insert on storage.objects;
create policy payment_proofs_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'payment-proofs'
              and (storage.foldername(name))[1] = (select auth.uid())::text
              and public.is_active_user());
drop policy if exists payment_proofs_select on storage.objects;
create policy payment_proofs_select on storage.objects for select to authenticated
  using (bucket_id = 'payment-proofs'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_finance()));
drop policy if exists payment_proofs_delete on storage.objects;
create policy payment_proofs_delete on storage.objects for delete to authenticated
  using (bucket_id = 'payment-proofs'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_finance()));

-- private documents (certificates, resumes, course materials, message
-- attachments): owner + admin; course material read is gated by the
-- course_materials table policy + signed URLs issued by the app.
drop policy if exists private_documents_insert on storage.objects;
create policy private_documents_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'private-documents'
              and ((storage.foldername(name))[1] = (select auth.uid())::text
                   or public.is_content_staff()));
drop policy if exists private_documents_select on storage.objects;
create policy private_documents_select on storage.objects for select to authenticated
  using (bucket_id = 'private-documents'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_admin() or public.is_content_staff()));
drop policy if exists private_documents_update on storage.objects;
create policy private_documents_update on storage.objects for update to authenticated
  using (bucket_id = 'private-documents'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_admin()))
  with check (bucket_id = 'private-documents'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_admin()));
drop policy if exists private_documents_delete on storage.objects;
create policy private_documents_delete on storage.objects for delete to authenticated
  using (bucket_id = 'private-documents'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_admin()));

-- confidential emergency/help attachments: owner + emergency staff.
drop policy if exists emergency_attachments_insert on storage.objects;
create policy emergency_attachments_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'emergency-attachments'
              and (storage.foldername(name))[1] = (select auth.uid())::text
              and public.is_active_user());
drop policy if exists emergency_attachments_select on storage.objects;
create policy emergency_attachments_select on storage.objects for select to authenticated
  using (bucket_id = 'emergency-attachments'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or public.is_emergency_staff()));
drop policy if exists emergency_attachments_delete on storage.objects;
create policy emergency_attachments_delete on storage.objects for delete to authenticated
  using (bucket_id = 'emergency-attachments' and public.is_admin());

-- ---------- 15. Indexes, checks, pagination (50k+ users) ----------
create index if not exists idx_profiles_camp on public.profiles(camp_id);
create index if not exists idx_profiles_created on public.profiles(created_at desc, id desc);
create index if not exists idx_jobs_feed on public.jobs(status, created_at desc, id desc);
create index if not exists idx_jobs_camp on public.jobs(camp_id, status);
create index if not exists idx_courses_feed on public.courses(status, created_at desc, id desc);
create index if not exists idx_enroll_course on public.enrollments(course_id, status);
create index if not exists idx_products_feed on public.products(status, created_at desc, id desc);
create index if not exists idx_products_category on public.products(category_id, status);
create index if not exists idx_orders_seller on public.orders(seller_id, status, created_at desc);
create index if not exists idx_posts_author on public.social_posts(author_id, created_at desc);
create index if not exists idx_posts_group on public.social_posts(group_id, status, created_at desc);
create index if not exists idx_comments_author on public.post_comments(author_id, created_at desc);
create index if not exists idx_stories_expiry on public.stories(expires_at);
create index if not exists idx_live_classes_starts on public.live_classes(starts_at);
create index if not exists idx_subscriptions_user on public.subscriptions(user_id, status, ends_at desc);
create index if not exists idx_payments_queue on public.payments(status, created_at desc, id desc);
create index if not exists idx_donations_donor on public.donations(donor_id, status, created_at desc);
create index if not exists idx_notifications_feed on public.notifications(user_id, created_at desc, id desc);
create index if not exists idx_emergency_queue on public.emergency_reports(status, priority, created_at desc);
create index if not exists idx_help_queue on public.help_requests(status, created_at desc);
create index if not exists idx_missing_camp on public.missing_children(camp_id, status, is_public);
create index if not exists idx_group_members_user on public.group_members(user_id);
create index if not exists idx_certificates_user on public.certificates(user_id, course_id);
create index if not exists idx_notices_feed on public.notices(status, is_pinned, created_at desc, id desc);
create index if not exists idx_places_category on public.places(category, status);
create index if not exists idx_volunteers_user on public.volunteers(user_id, status);
create index if not exists idx_reports_queue on public.reports(status, created_at desc);

do $$ begin
  alter table public.jobs add constraint jobs_salary_check
    check ((salary_min is null or salary_min >= 0)
       and (salary_max is null or salary_max >= 0)
       and (salary_min is null or salary_max is null or salary_max >= salary_min));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.courses add constraint courses_price_nonneg check (price >= 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.live_classes add constraint live_classes_time_check
    check (ends_at is null or ends_at > starts_at);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.ads add constraint ads_window_check
    check (ends_at is null or starts_at is null or ends_at > starts_at);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.subscriptions add constraint subscriptions_window_check
    check (ends_at is null or starts_at is null or ends_at > starts_at);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.orders add constraint orders_total_nonneg
    check (total_amount is null or total_amount >= 0);
exception when duplicate_object then null; end $$;

-- updated_at triggers for new tables
do $$ declare t text; begin
  foreach t in array array['admin_permissions','camp_blocks','institution_categories',
    'institutions','languages','translations','lessons','course_materials',
    'learning_progress','conversations','messages','job_alerts']
  loop
    execute format('drop trigger if exists set_updated_at on public.%I', t);
    execute format('create trigger set_updated_at before update on public.%I
                    for each row execute function public.set_updated_at()', t);
  end loop;
end $$;

-- ---------- 16. Function execute grants ----------
-- SECURITY DEFINER functions: fixed search_path (set at definition),
-- internal authorization checks, execute only for authenticated.
revoke execute on function public.review_payment(uuid,text,text) from public, anon;
revoke execute on function public.cancel_subscription(uuid) from public, anon;
revoke execute on function public.record_usage(text) from public, anon;
revoke execute on function public.audit_write(text,text,text,jsonb) from public, anon;
grant execute on function public.review_payment(uuid,text,text) to authenticated;
grant execute on function public.cancel_subscription(uuid) to authenticated;
grant execute on function public.record_usage(text) to authenticated;
-- audit_write stays internal: no grant to authenticated (forge-proof)
-- Helper predicates are safe to call (own status only) but keep anon out
-- of the privileged ones; RLS policies still evaluate them as owner.
revoke execute on function public.has_permission(text) from public, anon;
revoke execute on function public.is_finance() from public, anon;
revoke execute on function public.is_emergency_staff() from public, anon;
grant execute on function public.has_permission(text) to authenticated;
grant execute on function public.is_finance() to authenticated;
grant execute on function public.is_emergency_staff() to authenticated;

-- =====================================================================
-- FIRST ADMIN / FINANCE (run once in SQL Editor after signup; never
-- put service_role key in frontend or GitHub):
--   update public.profiles set role='admin' where id =
--     (select id from auth.users where email='you@example.com');
--   insert into public.admin_permissions(user_id, permission)
--   select id,'finance' from auth.users where email='finance@example.com'
--   on conflict do nothing;
-- Camp/block names are intentionally NOT seeded (no invented data):
-- import verified 33 camps / blocks into camps + camp_blocks.
-- =====================================================================

-- Audit every permission grant/revoke (append-only log)
create or replace function public.audit_admin_permission_change()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.audit_log(actor_id, action, entity, entity_id, details)
  values ((select auth.uid()),
          'admin_permission_' || lower(tg_op), 'admin_permissions',
          coalesce(new.user_id, old.user_id)::text,
          jsonb_build_object('permission', coalesce(new.permission, old.permission)));
  return coalesce(new, old);
end $$;
drop trigger if exists guard_admin_permissions_audit on public.admin_permissions;
create trigger guard_admin_permissions_audit
  after insert or update or delete on public.admin_permissions
  for each row execute function public.audit_admin_permission_change();
