# FortiBackup

An intelligent cloud-based backup and recovery system, built with Flutter,
Dart, and Supabase. One codebase produces two things:

- **Desktop agent** (Windows) - watches a folder, encrypts and deduplicates
  it into cloud storage on a schedule, and refuses to upload anything that
  looks like ransomware.
- **Web console** - a dashboard for monitoring the fleet, reviewing
  quarantined blocks, and restoring any snapshot with one click.

## Objectives -> code

| # | Objective | Where |
|---|---|---|
| a | Scheduler that backs up files automatically and sends them to the cloud | [`lib/services/agent_scheduler_service.dart`](lib/services/agent_scheduler_service.dart) - runs every 4h, plus a live filesystem watcher with debounce |
| b | Remove duplicate file blocks before upload | [`lib/services/block_splitter_service.dart`](lib/services/block_splitter_service.dart) - splits files into 4MB content-addressed blocks (SHA-256), uploads each unique hash exactly once |
| c | AES-256 encryption before files leave the user's computer | [`lib/services/crypto_service.dart`](lib/services/crypto_service.dart) - AES-256-GCM, PBKDF2 key derivation, encrypted entirely on the agent machine |
| d | Detect corrupted/ransomware-encrypted files and stop them overwriting good copies | [`lib/services/entropy_service.dart`](lib/services/entropy_service.dart) - Shannon entropy heuristic; a block scoring too high is quarantined and the run halts before anything reaches storage |
| e | Web dashboard with one-click recovery | [`lib/views/web_dashboard/restore_tab.dart`](lib/views/web_dashboard/restore_tab.dart) + [`lib/services/recovery_service.dart`](lib/services/recovery_service.dart) |

## Stack

Flutter + Dart end to end. The backend is Supabase: Postgres for snapshot
and block metadata, Supabase Storage for encrypted blocks, Supabase Auth for
console sign-in, and (optionally) two Supabase Edge Functions for the
quarantine email alert and a nightly storage cleanup job.

## Setup

1. Create a free project at [supabase.com](https://supabase.com).
2. Open the SQL editor and run [`supabase/migrations/0001_init.sql`](supabase/migrations/0001_init.sql). This creates every table, the dedup RPC, row-level security policies, realtime publication, and the `blocks` storage bucket.
3. Copy `.env.example` to `.env` and fill in your Project URL and anon/publishable key from Project Settings -> API.
4. `flutter pub get`, then run `flutter run --dart-define-from-file=.env`. Register an account (or use "Explore with sample data" on the login screen to browse the console with no backend at all).
   *(Optional)* To browse a populated console before any agent has checked in, run [`supabase/seed/demo_data.sql`](supabase/seed/demo_data.sql) - it fabricates 5 devices, ~150 blocks, ~45 snapshots and the matching quarantine alerts. Metadata only: every dashboard renders, but a restore has no ciphertext to download. It is idempotent and only ever touches its own rows.
   Undo it with [`supabase/seed/reset_data.sql`](supabase/seed/reset_data.sql), which removes the fabricated estate and leaves real agent rows alone (or wipes everything, if you uncomment Option B).
5. *(Optional)* Deploy the email-alert and cleanup edge functions - see [`supabase/functions/README.md`](supabase/functions/README.md) and then [`supabase/migrations/0002_edge_triggers.sql`](supabase/migrations/0002_edge_triggers.sql). Skip this if you don't need the admin alert email or automatic orphan cleanup; the 5 objectives above all work without it.

## Running the desktop agent

Point it at a folder, set a passphrase, and either wait for the 4-hour
schedule or click "Back up now". The passphrase is never sent anywhere - it
only exists in memory on the agent and in the operator's head when they type
it in to restore.

## Tests

```bash
flutter analyze
flutter test
```

Both are backend-independent: every service degrades to local-only behaviour
when Supabase isn't configured, which is also what happens automatically
under `flutter test`.
