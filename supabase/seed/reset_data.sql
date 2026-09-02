-- ===========================================================================
-- FortiBackup - clear seeded / test data
-- ===========================================================================
-- Undoes supabase/seed/demo_data.sql so the console shows nothing but what
-- your own agent has actually detected.
--
-- Pick ONE option below and run only that block. Option A is the safe one.
--
-- Neither option touches your schema, your RLS policies, your Auth users or
-- the storage bucket definition - only rows. Re-seeding later is just a
-- matter of running demo_data.sql again.
-- ===========================================================================


-- ===========================================================================
-- OPTION A - remove ONLY the fabricated demo estate  (recommended)
-- ===========================================================================
-- Deletes the 5 invented machines (DESKTOP-FINANCE-01, WS-DESIGN-07,
-- LAPTOP-CEO, SRV-FILESHARE-02, WS-DEV-03) and everything hanging off them.
-- Real rows written by your agent are matched by none of these predicates and
-- survive untouched.

begin;

delete from quarantine_alerts
  where device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO',
                        'SRV-FILESHARE-02','WS-DEV-03');

delete from system_alerts
  where id like 'sysalert_demo_%'
     or device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO',
                        'SRV-FILESHARE-02','WS-DEV-03');

delete from maintenance_runs where job like 'demo-%';

delete from snapshots where id like 'snap_demo_%';

delete from backup_blocks
  where device_name in ('DESKTOP-FINANCE-01','WS-DESIGN-07','LAPTOP-CEO',
                        'SRV-FILESHARE-02','WS-DEV-03')
    and position('\demo\' in source_path) > 0;

commit;


-- ===========================================================================
-- OPTION B - full reset, wipe EVERYTHING  (destructive)
-- ===========================================================================
-- Empties every table, demo and real alike, so the console is exactly as it
-- was before any device ever checked in. Use this if forti-test runs have
-- left rows you also want gone.
--
-- This cannot be undone. Uncomment the block to run it.
--
-- begin;
--
-- delete from quarantine_alerts;
-- delete from system_alerts;
-- delete from maintenance_runs;
-- delete from snapshots;
-- delete from backup_blocks;
--
-- commit;
--
-- AFTER OPTION B, also empty the `blocks` storage bucket by hand:
--   Supabase dashboard -> Storage -> blocks -> select all -> Delete.
--
-- SQL alone cannot do this properly. Deleting backup_blocks rows removes the
-- index, but the encrypted objects stay in the bucket - and once the rows are
-- gone, cleanup-orphaned-blocks can no longer find them either, because that
-- sweep scans backup_blocks for ref_count <= 0. Left behind, they are
-- unreachable bytes you are still paying storage for.
--
-- Nothing breaks if you skip it. Blocks are content-addressed, so the next
-- agent run re-uploads with `upsert: true` over the same object names.


-- ===========================================================================
-- Verify - run after either option
-- ===========================================================================

select 'snapshots'         as table_name, count(*) as rows from snapshots
union all select 'backup_blocks',      count(*) from backup_blocks
union all select 'quarantined blocks', count(*) from backup_blocks where is_quarantined
union all select 'quarantine_alerts',  count(*) from quarantine_alerts
union all select 'system_alerts',      count(*) from system_alerts
union all select 'maintenance_runs',   count(*) from maintenance_runs;

-- Which machines the console will now list. After Option A this should be
-- just your own PC; after Option B it should be empty until the next run.
select device_name, count(*) as snapshots, max("timestamp") as last_seen
from snapshots group by device_name order by device_name;
