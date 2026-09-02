-- Repairs a half-applied 0002_edge_triggers.sql.
--
-- 0002 contains a literal `<project-ref>` placeholder that must be replaced
-- with your project's ref before it is run. Applied as-is, it installs a
-- trigger on quarantine_alerts that calls net.http_post against the
-- un-substituted hostname, so EVERY insert into quarantine_alerts fails with:
--
--   ERROR: XX000: invalid URL
--   "https://<project-ref>.supabase.co/functions/v1/send-quarantine-alert":
--   Bad hostname
--
-- That breaks far more than the email alert. The desktop agent writes a
-- quarantine_alerts row whenever it detects ransomware, so a broken trigger
-- means detection works, the agent halts the file, and nothing ever reaches
-- the console. It also aborts the whole demo seed, since that inserts alerts
-- too.
--
-- Run this file to remove the broken plumbing. Detection, quarantine, the
-- Threats tab and one-click restore all work without it - the edge functions
-- are optional polish (see supabase/functions/README.md).

drop trigger if exists on_quarantine_alert_insert on quarantine_alerts;
drop function if exists public.notify_quarantine_alert();

-- The nightly cleanup cron carries the same placeholder. It only fires at
-- 03:30 UTC so it never blocked anything, but it can only ever fail.
do $$
begin
  perform cron.unschedule('cleanup-orphaned-blocks');
exception when others then
  null; -- pg_cron not installed, or the job was never scheduled
end $$;

-- ---------------------------------------------------------------------------
-- To re-enable the alerts later:
--   1. Deploy both edge functions (supabase/functions/README.md).
--   2. Re-run 0002_edge_triggers.sql with every `<project-ref>` replaced by
--      your real project ref - the subdomain of your Project URL.
--      For this project that is: your-project-ref
--
-- Even then, prefer a trigger that cannot take the insert down with it:
-- wrap the net.http_post in its own begin/exception block so a delivery
-- failure never blocks the agent from recording a threat.
-- ---------------------------------------------------------------------------
