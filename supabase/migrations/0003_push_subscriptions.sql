-- Web Push subscriptions, fanned out to by the send-quarantine-alert edge
-- function whenever a new quarantine_alerts row is inserted. See
-- lib/services/push_service_web.dart for the client side and
-- supabase/functions/send-quarantine-alert/index.ts for the sender.

create table if not exists push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);

alter table push_subscriptions enable row level security;

-- Same shared-estate model as every other table in 0001_init.sql: any
-- signed-in tester can register a subscription, and the edge function
-- (via the service-role key, which bypasses RLS entirely) fans out to all
-- of them - there is no per-user ownership anywhere else in this app either.
drop policy if exists "authenticated full access" on push_subscriptions;
create policy "authenticated full access" on push_subscriptions
  for all to authenticated using (true) with check (true);
