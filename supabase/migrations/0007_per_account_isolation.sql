-- ===========================================================================
-- Per-account isolation
-- ===========================================================================
-- Replaces the shared-estate model from 0001_init.sql. Each account now sees
-- only the machines its own agent backed up: register an account, sign the
-- agent in with it, and that pairing owns its data end to end.
--
-- Everything is wiped first. That is deliberate and was asked for - it also
-- removes the only genuinely dangerous step, which would otherwise be
-- guessing which account should inherit the pre-existing rows.
--
-- RUN THIS WHOLE FILE IN ONE GO. It is a single transaction: if any statement
-- fails, nothing is applied.
--
-- Deploy the matching app build at the same time. The agent must write
-- ciphertext to `{user_id}/{hash}.bin`; an older build writing to `{hash}.bin`
-- will be rejected by the storage policies at the bottom of this file.
-- ===========================================================================

begin;

-- ---------------------------------------------------------------------------
-- 1. Clean slate
-- ---------------------------------------------------------------------------
delete from quarantine_alerts;
delete from system_alerts;
delete from maintenance_runs;
delete from snapshots;
delete from backup_blocks;

-- ---------------------------------------------------------------------------
-- 2. Ownership columns
--
-- `default auth.uid()` means no client change is needed to populate these:
-- the agent inserts over PostgREST with the signed-in user's JWT, so Postgres
-- already knows who it is. on delete cascade so removing an account removes
-- its estate rather than orphaning it.
-- ---------------------------------------------------------------------------
alter table snapshots
  add column if not exists user_id uuid not null default auth.uid()
  references auth.users(id) on delete cascade;

alter table backup_blocks
  add column if not exists user_id uuid not null default auth.uid()
  references auth.users(id) on delete cascade;

alter table system_alerts
  add column if not exists user_id uuid default auth.uid()
  references auth.users(id) on delete cascade;

-- quarantine_alerts already gained user_id in 0005; make sure it exists for
-- projects that skipped that migration.
alter table quarantine_alerts
  add column if not exists user_id uuid default auth.uid()
  references auth.users(id) on delete set null;

create index if not exists snapshots_user_id_idx     on snapshots (user_id);
create index if not exists backup_blocks_user_id_idx on backup_blocks (user_id);
create index if not exists system_alerts_user_id_idx on system_alerts (user_id);

-- ---------------------------------------------------------------------------
-- 3. Composite primary keys
--
-- This is the part that makes isolation actually work rather than merely
-- appear to. `backup_blocks.id` IS the content hash, so two accounts backing
-- up the same file produce the same id. Under a single-column PK the second
-- account's insert collides with a row it is not allowed to see, and the
-- upsert fails outright. Keying on (id, user_id) lets identical content exist
-- once per owner.
--
-- snapshots gets the same treatment because the agent builds ids as
-- `snap_YYYYMMDD_HHMMSS` with no device or account component, so two agents
-- finishing a run in the same second would otherwise collide too.
-- ---------------------------------------------------------------------------
alter table backup_blocks drop constraint if exists backup_blocks_pkey;
alter table backup_blocks add primary key (id, user_id);

alter table snapshots drop constraint if exists snapshots_pkey;
alter table snapshots add primary key (id, user_id);

-- ---------------------------------------------------------------------------
-- 4. Owner-scoped RLS, replacing `using (true)`
-- ---------------------------------------------------------------------------
drop policy if exists "authenticated full access" on snapshots;
create policy "own snapshots" on snapshots
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "authenticated full access" on backup_blocks;
create policy "own blocks" on backup_blocks
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "authenticated full access" on quarantine_alerts;
create policy "own quarantine alerts" on quarantine_alerts
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "authenticated full access" on system_alerts;
create policy "own system alerts" on system_alerts
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- maintenance_runs stays a shared, read-only job log. It records nightly
-- storage sweeps across the whole bucket and carries no per-account data.

-- ---------------------------------------------------------------------------
-- 5. Dedup claim, rescoped
--
-- Without the user_id predicate this function would still run as the caller
-- and hit RLS, but scoping it explicitly keeps the intent obvious: you can
-- only ever claim your OWN block. Cross-account deduplication is gone by
-- design - that is the price of isolation, and it has to be, because two
-- accounts encrypt with different passphrases and so produce different
-- ciphertext for identical plaintext.
-- ---------------------------------------------------------------------------
create or replace function claim_block(p_hash text) returns boolean
language plpgsql as $$
declare
  hit boolean;
begin
  update backup_blocks
    set ref_count = ref_count + 1, last_seen_at = now()
    where id = p_hash and user_id = auth.uid()
    returning true into hit;
  return coalesce(hit, false);
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Storage, scoped to a per-account folder
--
-- Objects move from `{hash}.bin` to `{user_id}/{hash}.bin`. This is not
-- cosmetic. The object name was previously derived from content alone, so two
-- accounts backing up the same file wrote to the same path - and because each
-- encrypts with its own passphrase, the second upload would overwrite the
-- first account's ciphertext with bytes it cannot decrypt. Silent, permanent
-- data loss on restore. The folder prefix makes that impossible.
-- ---------------------------------------------------------------------------
drop policy if exists "authenticated read blocks"   on storage.objects;
drop policy if exists "authenticated upload blocks" on storage.objects;
drop policy if exists "authenticated update blocks" on storage.objects;
drop policy if exists "authenticated delete blocks" on storage.objects;

create policy "own blocks read" on storage.objects
  for select to authenticated
  using (bucket_id = 'blocks'
         and (storage.foldername(name))[1] = auth.uid()::text);

create policy "own blocks upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'blocks'
              and (storage.foldername(name))[1] = auth.uid()::text);

create policy "own blocks update" on storage.objects
  for update to authenticated
  using (bucket_id = 'blocks'
         and (storage.foldername(name))[1] = auth.uid()::text);

create policy "own blocks delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'blocks'
         and (storage.foldername(name))[1] = auth.uid()::text);

commit;

-- ---------------------------------------------------------------------------
-- Any ciphertext written before this migration is now unreachable: it sits at
-- the bucket root, which matches no policy. Clear it out in
-- Storage -> blocks -> select all -> Delete. The index rows are already gone,
-- so nothing references it.
-- ---------------------------------------------------------------------------

select 'snapshots' as table_name, count(*) as rows from snapshots
union all select 'backup_blocks',     count(*) from backup_blocks
union all select 'quarantine_alerts', count(*) from quarantine_alerts
union all select 'system_alerts',     count(*) from system_alerts;
