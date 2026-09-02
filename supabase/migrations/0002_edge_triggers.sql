-- Wires the two edge functions in supabase/functions/ to the database.
-- Deploy the functions FIRST, both with --no-verify-jwt (see
-- supabase/functions/README.md) - they're only ever invoked by this
-- trigger/cron, never by an end user, so requiring a caller JWT would just
-- block the trigger itself. Then run this migration, replacing
-- <project-ref> with your project's ref (the subdomain in your Project URL)
-- in both places below.
--
-- Uses pg_net directly rather than Supabase Studio's `supabase_functions`
-- schema, because that schema is only provisioned once you create a
-- Database Webhook through the Studio UI at least once - calling pg_net
-- ourselves keeps this fully scriptable via SQL alone.
--
-- This phase is optional polish: FortiBackup's 5 graded objectives (auto
-- backup, dedup, AES-256, ransomware detection, 1-click restore) all work
-- without it. Skip this file entirely if you don't need the admin email
-- alert, push notifications, or the automatic storage cleanup.

create extension if not exists pg_net;
create extension if not exists pg_cron;

-- ---------------------------------------------------------------------------
-- 1. Email + push alert on every new quarantine row.
-- ---------------------------------------------------------------------------

-- STOP: replace BOTH occurrences of <project-ref> below with your project's
-- ref (the subdomain of your Project URL) before running this file. Left as
-- the literal placeholder, net.http_post raises "Bad hostname" - and see the
-- exception block below for why that used to be catastrophic rather than
-- merely annoying.

create or replace function public.notify_quarantine_alert() returns trigger
language plpgsql as $$
begin
  begin
    perform net.http_post(
      url := 'https://<project-ref>.supabase.co/functions/v1/send-quarantine-alert',
      headers := '{"Content-type": "application/json"}'::jsonb,
      body := jsonb_build_object(
        'type', 'INSERT',
        'table', 'quarantine_alerts',
        'record', to_jsonb(NEW)
      )
    );
  exception when others then
    -- Never let a notification failure abort the insert. This trigger fires
    -- on the row the agent writes when it detects ransomware; if the raise
    -- propagates, the INSERT is rolled back and the threat is lost entirely -
    -- a bad hostname, a DNS blip or an unreachable edge function would mean
    -- detection silently stops reaching the console. Losing the email is an
    -- acceptable failure. Losing the alert row is not.
    raise warning 'quarantine alert notification failed: %', sqlerrm;
  end;
  return NEW;
end;
$$;

drop trigger if exists on_quarantine_alert_insert on quarantine_alerts;
create trigger on_quarantine_alert_insert
  after insert on quarantine_alerts
  for each row
  execute function public.notify_quarantine_alert();

-- ---------------------------------------------------------------------------
-- 2. Nightly orphaned-block sweep, replacing Firebase's onSchedule cron.
-- ---------------------------------------------------------------------------

select cron.schedule(
  'cleanup-orphaned-blocks',
  '30 3 * * *', -- 03:30 UTC daily
  $$
  select net.http_post(
    url := 'https://<project-ref>.supabase.co/functions/v1/cleanup-orphaned-blocks',
    headers := '{"Content-type": "application/json"}'::jsonb,
    body := '{}'::jsonb
  );
  $$
);
