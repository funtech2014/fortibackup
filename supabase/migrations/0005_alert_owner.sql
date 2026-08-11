-- Attributes each quarantine alert to the account that raised it, so the
-- notification can go to that person's registered email instead of one
-- hard-coded admin address.
--
-- `default auth.uid()` fills this in automatically: the desktop agent inserts
-- over PostgREST using the signed-in user's JWT, so Postgres already knows
-- who it is. No client-side change is needed for this to start populating.
--
-- Nullable on purpose - a row inserted by the service role (or any row that
-- predates this migration) has no owner, and the edge function falls back to
-- SECURITY_ADMIN_EMAIL in that case rather than dropping the alert.

alter table quarantine_alerts
  add column if not exists user_id uuid default auth.uid()
  references auth.users(id) on delete set null;

create index if not exists quarantine_alerts_user_id_idx
  on quarantine_alerts (user_id);
