# Edge functions

Optional polish, not required for the app's 5 graded objectives to work.
Replaces the old Firebase Cloud Functions project (`functions/`, deleted in
this migration) with two Supabase Edge Functions.

## Deploy

```bash
supabase login
supabase link --project-ref <project-ref>
supabase functions deploy send-quarantine-alert
supabase functions deploy cleanup-orphaned-blocks
```

`SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are provided automatically at
runtime by the platform - no secrets needed for those. If you want the
quarantine email to actually send, set the mailer secrets first:

```bash
supabase secrets set RESEND_API_KEY=... SECURITY_ADMIN_EMAIL=you@example.com
# or SENDGRID_API_KEY instead of RESEND_API_KEY
```

### Who receives the alert

The alert goes to **the registered email of the account that raised it** -
`quarantine_alerts.user_id` is stamped with `auth.uid()` on insert, and the
function looks that user's email up with the service-role key.
`SECURITY_ADMIN_EMAIL` is only a fallback, used when a row has no owner (a
service-role insert, or a row predating migration `0005`).

> **Sandbox limitation:** with Resend's shared `onboarding@resend.dev` sender
> and no verified domain, Resend refuses to deliver to any address except the
> one that owns the Resend account, returning a 403 that lands in
> `quarantine_alerts.notification_error`. To alert testers at their own
> addresses, verify a domain at resend.com/domains and point
> `ALERT_FROM_EMAIL` at an address on it.

For Web Push (the browser notification toggle on the dashboard, and the
in-app SnackBar/desktop toast that ride the same alert), set the VAPID
secrets too. The public key also has to match the one baked into
`lib/push_options.dart` - regenerate both together with
`npx web-push generate-vapid-keys` if you ever rotate them:

```bash
supabase secrets set VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=... VAPID_SUBJECT=mailto:you@example.com
```

Then run `supabase/migrations/0002_edge_triggers.sql` (replace
`<project-ref>` with your project's ref in both places) to wire the database
webhook and the nightly cron job to the functions you just deployed, and
`supabase/migrations/0003_push_subscriptions.sql` for the push subscriptions
table.
