-- FortiBackup schema: replaces the Firestore collections
-- (snapshots, backup_blocks, quarantine_alerts, system_alerts) and the
-- Firebase Storage `blocks/` prefix with Postgres tables + a Storage bucket.
--
-- Run this once in the Supabase SQL editor (or via `supabase db push` if
-- you're using the CLI) against a fresh project, then paste the project's
-- URL and anon/publishable key into lib/supabase_options.dart.

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table if not exists snapshots (
  id text primary key,
  device_name text not null,
  "timestamp" timestamptz not null,
  started_at timestamptz,
  total_files int not null default 0,
  block_hashes text[] not null default '{}',
  status text not null default 'success',
  logical_bytes bigint not null default 0,
  bytes_uploaded bigint not null default 0,
  duration_ms bigint,
  unique_blocks int,
  skipped_files text[] not null default '{}',
  quarantined_paths text[] not null default '{}',
  files jsonb not null default '[]',
  platform text,
  os_version text,
  agent_version text,
  restore_requested_at timestamptz
);

create table if not exists backup_blocks (
  id text primary key, -- sha256 hash of the plaintext block
  file_hash text not null,
  size_bytes bigint not null default 0,
  is_quarantined boolean not null default false,
  entropy_score double precision not null default 0,
  created_at timestamptz not null default now(),
  source_path text default '',
  device_name text default '',
  ref_count int not null default 0,
  storage_path text,
  last_seen_at timestamptz default now()
);

create table if not exists quarantine_alerts (
  id uuid primary key default gen_random_uuid(),
  file_hash text,
  source_path text,
  device_name text,
  size_bytes bigint,
  entropy_score double precision,
  threshold double precision,
  classification text,
  detected_at timestamptz not null default now(),
  resolved boolean not null default false,
  severity text,
  notified_at timestamptz,
  notification_delivered boolean,
  notification_provider text,
  notification_error text
);

create table if not exists system_alerts (
  id text primary key,
  type text,
  severity text,
  title text,
  message text,
  device_name text,
  source_path text,
  file_hash text,
  entropy_score double precision,
  classification text,
  quarantine_alert_id text,
  acknowledged boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists maintenance_runs (
  id uuid primary key default gen_random_uuid(),
  job text,
  scanned int,
  deleted int,
  missing_objects int,
  failed int,
  reclaimed_bytes bigint,
  duration_ms bigint,
  ran_at timestamptz not null default now()
);

create index if not exists backup_blocks_ref_count_idx
  on backup_blocks (ref_count) where ref_count <= 0;

-- ---------------------------------------------------------------------------
-- Atomic dedup claim - replaces the Firestore runTransaction refCount bump.
-- A single UPDATE...RETURNING is already atomic, so concurrent agents backing
-- up the same block cannot lose an increment.
-- ---------------------------------------------------------------------------

create or replace function claim_block(p_hash text) returns boolean
language plpgsql as $$
declare
  hit boolean;
begin
  update backup_blocks
    set ref_count = ref_count + 1, last_seen_at = now()
    where id = p_hash
    returning true into hit;
  return coalesce(hit, false);
end;
$$;

-- ---------------------------------------------------------------------------
-- Row Level Security - any signed-in tester can read/write the shared estate.
-- The app has no per-user ownership field (a snapshot belongs to a device,
-- not an account), so this mirrors a shared team estate rather than
-- per-tenant isolation.
-- ---------------------------------------------------------------------------

alter table snapshots enable row level security;
alter table backup_blocks enable row level security;
alter table quarantine_alerts enable row level security;
alter table system_alerts enable row level security;
alter table maintenance_runs enable row level security;

-- Dropped first so this file can be re-run against a project that already
-- has it applied: Postgres has no `create policy if not exists`, and without
-- the drops a second run aborts on the first policy with error 42710.
drop policy if exists "authenticated full access" on snapshots;
create policy "authenticated full access" on snapshots
  for all to authenticated using (true) with check (true);
drop policy if exists "authenticated full access" on backup_blocks;
create policy "authenticated full access" on backup_blocks
  for all to authenticated using (true) with check (true);
drop policy if exists "authenticated full access" on quarantine_alerts;
create policy "authenticated full access" on quarantine_alerts
  for all to authenticated using (true) with check (true);
drop policy if exists "authenticated full access" on system_alerts;
create policy "authenticated full access" on system_alerts
  for all to authenticated using (true) with check (true);
drop policy if exists "authenticated read" on maintenance_runs;
create policy "authenticated read" on maintenance_runs
  for select to authenticated using (true);

-- ---------------------------------------------------------------------------
-- Realtime - DashboardProvider streams these two tables live.
-- ---------------------------------------------------------------------------

-- `add table` errors if the table is already published, so each one is
-- guarded to keep this file re-runnable.
do $$ begin
  alter publication supabase_realtime add table snapshots;
exception when duplicate_object then null;
end $$;

do $$ begin
  alter publication supabase_realtime add table backup_blocks;
exception when duplicate_object then null;
end $$;

do $$ begin
  alter publication supabase_realtime add table quarantine_alerts;
exception when duplicate_object then null;
end $$;

-- ---------------------------------------------------------------------------
-- Storage - one private bucket holding encrypted blocks at `{hash}.bin`.
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public)
values ('blocks', 'blocks', false)
on conflict (id) do nothing;

drop policy if exists "authenticated read blocks" on storage.objects;
create policy "authenticated read blocks" on storage.objects
  for select to authenticated using (bucket_id = 'blocks');
drop policy if exists "authenticated upload blocks" on storage.objects;
create policy "authenticated upload blocks" on storage.objects
  for insert to authenticated with check (bucket_id = 'blocks');
drop policy if exists "authenticated update blocks" on storage.objects;
create policy "authenticated update blocks" on storage.objects
  for update to authenticated using (bucket_id = 'blocks');
