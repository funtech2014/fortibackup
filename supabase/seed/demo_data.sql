-- ===========================================================================
-- FortiBackup - demo / seed data
-- ===========================================================================
-- Populates the web console with a realistic backup estate so every tab shows
-- live data instead of an empty state:
--
--   * 5 devices that have been checking in for ~12 days
--   * ~150 content-addressed blocks (a handful high-entropy / quarantined)
--   * ~45 snapshots (backup runs) with per-file manifests, spread over time
--   * matching quarantine_alerts + system_alerts for the flagged blocks
--   * 6 nightly maintenance_runs
--
-- PREREQUISITE: run supabase/migrations/0001_init.sql first (0002-0005 are
-- optional and not required for this seed).
--
-- HOW TO RUN: open the Supabase SQL editor, paste this whole file, Run.
--
-- SAFE TO RE-RUN: the first statements delete only rows this script created
-- (keyed on the synthetic device names / id prefixes / path marker below).
-- Real agent data is never touched.
--
-- NOT SEEDED: the encrypted block ciphertext in Storage. All dashboards,
-- metrics, threat cards, snapshot history and file manifests render; an
-- actual byte-for-byte "restore" download has nothing to fetch. That is
-- expected for a metadata-only demo.
-- ===========================================================================

begin;

-- ---------------------------------------------------------------------------
-- 0. Remove any previous run of this script
-- ---------------------------------------------------------------------------
delete from quarantine_alerts
  where device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO',
                        'SRV-FILESHARE-02','WS-DEV-03');
delete from system_alerts
  where device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO',
                        'SRV-FILESHARE-02','WS-DEV-03');
delete from maintenance_runs where job like 'demo-%';
delete from snapshots where id like 'snap_demo_%';
delete from backup_blocks
  where device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO',
                        'SRV-FILESHARE-02','WS-DEV-03')
    and position('\demo\' in source_path) > 0;

-- ---------------------------------------------------------------------------
-- 1. backup_blocks  - the unique content-addressed chunks in cold storage
--    id == file_hash == a 64-hex SHA-256 (two md5s concatenated here).
--    The first 8 rows are the "looks like ransomware" blocks: entropy above
--    BackupBlock.entropyThreshold (7.8), quarantined, ref_count 0, no object.
-- ---------------------------------------------------------------------------
with dev(didx, name, root) as (
  values
    (0, 'DESKTOP-FINANCE-01', 'C:\demo\Finance'),
    (1, 'WS-DESIGN-07',       'C:\demo\Design'),
    (2, 'LAPTOP-CEO',         'C:\demo\Exec'),
    (3, 'SRV-FILESHARE-02',   'C:\demo\Shares'),
    (4, 'WS-DEV-03',          'C:\demo\Dev')
),
seed_ids as (
  select
    g,
    g % 5                                                     as didx,
    (g <= 8)                                                  as is_quar,
    md5(random()::text || g::text) ||
      md5(clock_timestamp()::text || g::text || random()::text) as id
  from generate_series(1, 150) g
),
blk as (
  select
    seed_ids.id,
    seed_ids.is_quar,
    dev.name as device_name,
    dev.root || '\'
      || (array['reports','assets','contracts','archive','src','media','db_exports'])[1 + floor(random() * 7)::int]
      || '\file_' || seed_ids.g || '.'
      || (array['xlsx','psd','docx','pdf','zip','mp4','sql','pptx'])[1 + floor(random() * 8)::int] as source_path,
    (131072 + floor(random() * 4063232))::bigint as size_bytes,
    case
      when seed_ids.is_quar then round((7.80 + random() * 0.18)::numeric, 3)::double precision
      else round((3.90 + random() * 2.60)::numeric, 3)::double precision
    end as entropy_score,
    (now() - (random() * interval '12 days') - interval '2 hours') as created_at
  from seed_ids
  join dev on dev.didx = seed_ids.didx
)
insert into backup_blocks
  (id, file_hash, size_bytes, is_quarantined, entropy_score, created_at,
   source_path, device_name, ref_count, storage_path, last_seen_at)
select
  id, id, size_bytes, is_quar, entropy_score, created_at,
  source_path, device_name,
  case when is_quar then 0 else 1 + floor(random() * 11)::int end,
  case when is_quar then null else id || '.bin' end,
  case when is_quar then created_at else created_at + (random() * interval '3 days') end
from blk;

-- ---------------------------------------------------------------------------
-- 2. snapshots  - one row per backup run, newest ~30 min ago going back ~12d.
--    block_hashes references real block ids (with a few intra-run duplicates,
--    which is exactly what dedup reclaims). files[] is a partial manifest.
-- ---------------------------------------------------------------------------
do $$
declare
  dev            record;
  n_snaps        int;
  s              int;
  k              int;
  f              int;
  fcount         int;
  ts             timestamptz;
  sid            text;
  hashes         text[];
  quar_hashes    text[];
  chosen         text[];
  dupes          text[];
  all_hashes     text[];
  fhashes        text[];
  run_status     text;
  qpaths         text[];
  logical_b      bigint;
  distinct_bytes bigint;
  uploaded       bigint;
  fbytes         bigint;
  manifest       jsonb;
begin
  for dev in
    select * from (values
      ('DESKTOP-FINANCE-01', 'desktopfinance01', '"Windows 11 Pro" 10.0 (Build 26100)'),
      ('WS-DESIGN-07',       'wsdesign07',       '"Windows 11 Enterprise" 10.0 (Build 22631)'),
      ('LAPTOP-CEO',         'laptopceo',        '"Windows 11 Pro" 10.0 (Build 26100)'),
      ('SRV-FILESHARE-02',   'srvfileshare02',   'Windows Server 2022 10.0 (Build 20348)'),
      ('WS-DEV-03',          'wsdev03',          '"Windows 10 Pro" 10.0 (Build 19045)')
    ) as t(name, slug, os)
  loop
    select array_agg(id) into hashes
      from backup_blocks
      where device_name = dev.name and not is_quarantined
        and position('\demo\' in source_path) > 0;
    select array_agg(id) into quar_hashes
      from backup_blocks
      where device_name = dev.name and is_quarantined
        and position('\demo\' in source_path) > 0;

    if hashes is null then continue; end if;

    n_snaps := 6 + floor(random() * 7)::int;          -- 6..12 runs per device

    for s in 1..n_snaps loop
      -- newest run (s = n_snaps) lands ~0-30 min ago; each earlier run is
      -- another 4-8h back, so the fleet sits comfortably inside its RPO.
      ts := now()
            - ((n_snaps - s) * (interval '4 hours' + random() * interval '4 hours'))
            - random() * interval '30 minutes';

      -- working set of blocks for this run
      k := greatest(3, least(array_length(hashes, 1), 8 + floor(random() * 20)::int));
      select array_agg(x.h) into chosen
        from (select h from unnest(hashes) h order by random() limit k) x;

      -- a few duplicate references (reclaimed by block-level dedup)
      select array_agg(x.h) into dupes
        from (select h from unnest(chosen) h order by random()
              limit 1 + floor(random() * 3)::int) x;
      all_hashes := chosen || coalesce(dupes, array[]::text[]);

      run_status := 'success';
      qpaths := array[]::text[];

      -- ~1 run in 5 still has an unresolved quarantined block in the folder
      if quar_hashes is not null and random() < 0.20 then
        all_hashes := all_hashes || quar_hashes[1];
        run_status := 'flagged';
        -- only the block actually referenced above, so quarantined_paths
        -- matches what this run really tripped on
        select array_agg(b.source_path) into qpaths
          from backup_blocks b where b.id = quar_hashes[1];
      end if;

      -- the single most recent run on one machine is mid-restore
      if s = n_snaps and dev.name = 'LAPTOP-CEO' then
        run_status := 'restoring';
      end if;

      select coalesce(sum(b.size_bytes), 0) into logical_b
        from unnest(all_hashes) hh
        join backup_blocks b on b.id = hh;

      select coalesce(sum(b.size_bytes), 0) into distinct_bytes
        from (select distinct hh from unnest(all_hashes) hh) u
        join backup_blocks b on b.id = u.hh
        where not b.is_quarantined;

      -- ciphertext actually pushed this run: the rest hit the dedup shortcut
      uploaded := round(distinct_bytes * (0.12 + random() * 0.35))::bigint;

      -- partial per-file manifest over the chosen blocks
      fcount := 6 + floor(random() * 9)::int;          -- 6..14 files
      manifest := '[]'::jsonb;
      for f in 1..fcount loop
        select array_agg(x.h) into fhashes
          from (select h from unnest(chosen) h order by random()
                limit 1 + floor(random() * 4)::int) x;
        fhashes := coalesce(fhashes, array[]::text[]);
        select coalesce(sum(b.size_bytes), 0) into fbytes
          from unnest(fhashes) hh
          join backup_blocks b on b.id = hh;
        manifest := manifest || jsonb_build_object(
          'relative_path',
            (array['reports','assets','contracts','archive','src'])[1 + floor(random() * 5)::int]
            || '/2026/' || to_char(ts, '"Q"Q') || '/item_' || f || '.'
            || (array['xlsx','psd','docx','pdf','sql'])[1 + floor(random() * 5)::int],
          'block_hashes', to_jsonb(fhashes),
          'size_bytes', fbytes
        );
      end loop;

      sid := 'snap_demo_' || dev.slug || '_' || to_char(ts, 'YYYYMMDD_HH24MISS');

      insert into snapshots
        (id, device_name, "timestamp", started_at, total_files, block_hashes,
         status, logical_bytes, bytes_uploaded, duration_ms, unique_blocks,
         skipped_files, quarantined_paths, files, platform, os_version, agent_version)
      values
        (sid, dev.name, ts,
         ts - (interval '1 second' * (20 + floor(random() * 400)::int)),
         fcount, all_hashes,
         run_status, logical_b, uploaded,
         (20000 + floor(random() * 600000))::bigint,
         (select count(distinct h) from unnest(all_hashes) h),
         case when random() < 0.30 then array['~$tempfile.docx','Thumbs.db'] else array[]::text[] end,
         qpaths, manifest, 'windows', dev.os, '1.4.2+demo')
      on conflict (id) do nothing;
    end loop;
  end loop;
end $$;

-- Reconcile ref_count with how many demo snapshots actually reference each
-- (non-quarantined) block. Unreferenced blocks keep their random count > 0,
-- which is a legitimate state: freshly uploaded, not yet in a snapshot.
update backup_blocks b
set ref_count = sub.cnt
from (
  select h as id, count(*)::int as cnt
  from snapshots s, unnest(s.block_hashes) h
  where s.id like 'snap_demo_%'
  group by h
) sub
where b.id = sub.id and not b.is_quarantined;

-- ---------------------------------------------------------------------------
-- 3. quarantine_alerts  - one per quarantined block (drives the realtime
--    toast + the Threats tab header count).
-- ---------------------------------------------------------------------------
insert into quarantine_alerts
  (file_hash, source_path, device_name, size_bytes, entropy_score, threshold,
   classification, detected_at, resolved, severity,
   notified_at, notification_delivered, notification_provider)
select
  b.id, b.source_path, b.device_name, b.size_bytes, b.entropy_score, 7.8,
  case
    when b.entropy_score >= 7.95 then 'ransomware-encrypted'
    when b.entropy_score >= 7.88 then 'likely-encrypted'
    else 'high-entropy-archive'
  end,
  b.created_at + interval '3 minutes',
  (random() < 0.35),
  case
    when b.entropy_score >= 7.95 then 'critical'
    when b.entropy_score >= 7.88 then 'high'
    else 'medium'
  end,
  b.created_at + interval '3 minutes 12 seconds',
  true, 'resend'
from backup_blocks b
where b.is_quarantined
  and b.device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO',
                        'SRV-FILESHARE-02','WS-DEV-03')
  and position('\demo\' in b.source_path) > 0;

-- ---------------------------------------------------------------------------
-- 4. system_alerts  - operator-facing incident log for the same events.
-- ---------------------------------------------------------------------------
insert into system_alerts
  (id, type, severity, title, message, device_name, source_path, file_hash,
   entropy_score, classification, acknowledged, created_at)
select
  'sysalert_demo_' || left(b.id, 16),
  'quarantine',
  case when b.entropy_score >= 7.95 then 'critical' else 'high' end,
  'Ransomware heuristic tripped on ' || b.device_name,
  'Block ' || left(b.id, 12) || '… from ' || b.source_path
    || ' scored ' || round(b.entropy_score::numeric, 2)
    || ' bits/byte and was withheld from cold storage.',
  b.device_name, b.source_path, b.id, b.entropy_score,
  case when b.entropy_score >= 7.95 then 'ransomware-encrypted' else 'likely-encrypted' end,
  (random() < 0.40),
  b.created_at + interval '3 minutes'
from backup_blocks b
where b.is_quarantined
  and b.device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO',
                        'SRV-FILESHARE-02','WS-DEV-03')
  and position('\demo\' in b.source_path) > 0;

-- ---------------------------------------------------------------------------
-- 5. maintenance_runs  - the last 6 nightly orphaned-block sweeps.
-- ---------------------------------------------------------------------------
insert into maintenance_runs
  (job, scanned, deleted, missing_objects, failed, reclaimed_bytes, duration_ms, ran_at)
select
  'demo-cleanup-orphaned-blocks',
  120 + floor(random() * 60)::int,
  floor(random() * 8)::int,
  floor(random() * 2)::int,
  0,
  (floor(random() * 6)::bigint) * 4194304,
  (800 + floor(random() * 4000))::bigint,
  date_trunc('day', now()) - (g || ' days')::interval + interval '3 hours 30 minutes'
from generate_series(1, 6) g;

-- ---------------------------------------------------------------------------
-- 6. Make sure the console can stream the alerts we just inserted.
--    DashboardProvider calls .stream() on quarantine_alerts, which needs the
--    table in the realtime publication (0001_init.sql only added snapshots
--    and backup_blocks). No-op if it is already a member.
-- ---------------------------------------------------------------------------
do $$
begin
  alter publication supabase_realtime add table quarantine_alerts;
exception when others then
  -- already published, or publication managed elsewhere
  null;
end $$;

commit;

-- ---------------------------------------------------------------------------
-- What landed
-- ---------------------------------------------------------------------------
select 'backup_blocks'     as seeded, count(*) as row_count from backup_blocks
  where device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO','SRV-FILESHARE-02','WS-DEV-03')
union all select 'backup_blocks (quarantined)', count(*) from backup_blocks
  where is_quarantined and device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO','SRV-FILESHARE-02','WS-DEV-03')
union all select 'snapshots', count(*) from snapshots where id like 'snap_demo_%'
union all select 'snapshots (flagged)', count(*) from snapshots where id like 'snap_demo_%' and status = 'flagged'
union all select 'quarantine_alerts', count(*) from quarantine_alerts
  where device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO','SRV-FILESHARE-02','WS-DEV-03')
union all select 'system_alerts', count(*) from system_alerts where id like 'sysalert_demo_%'
union all select 'maintenance_runs', count(*) from maintenance_runs where job like 'demo-%';
