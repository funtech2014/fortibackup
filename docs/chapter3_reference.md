# Chapter 3 Reference Material — FortiBackup

This is raw reference material pulled directly from the actual FortiBackup
codebase (not finished chapter prose). Feed it to an AI writing tool, or
write from it directly, to produce "Chapter Three: System Methodology and
System Design." Screenshots referenced under Section 5 are yours to capture
and drop in as figures.

---

## 1. System Development Methodology

**Methodology used: Agile — Iterative and Incremental Development Model**,
with **Object-Oriented Analysis and Design (OOAD)** as the modelling
approach for the system's internal structure.

### Why Agile (justify with what actually happened)

The system was not built in one linear pass. It was developed as a series
of short iterations, each one adding a working, testable increment on top
of the last:

1. Core backend migration (Firebase → Supabase: auth, database, storage,
   realtime)
2. Removal of placeholder/mock data, switch to fully live data
3. Platform support (Windows desktop agent alongside the web console)
4. Core feature correctness fixes (folder picker, configurable backup
   interval, restore performance)
5. Notification layer (web push, desktop native notifications, email
   alerts)
6. Full UI/UX redesign of the web console
7. Bug-fixing iterations driven by real usage/testing (status badges,
   dedup percentage calculation, timestamp handling, notification
   presentation)

Each iteration followed the same short cycle: **implement → static
analysis → automated tests → build verification → manual verification →
feedback → next iteration.** Requirements were refined progressively
rather than being fully fixed at the start (e.g. the notification
requirement grew from "add push notifications" to "route alerts to each
user's own registered email" only after the first version was reviewed).
This is the defining trait of Agile/iterative development as opposed to
Waterfall, where every requirement must be frozen before implementation
begins.

**Suggested justification paragraph for the chapter:** Agile was chosen
over Waterfall because requirements for a security-focused backup system
evolve as threats and usability issues are discovered through testing;
because a single-developer academic project benefits from continuous,
short feedback loops rather than large up-front specification; and because
each of the five project objectives (auto-backup, deduplication,
encryption, ransomware detection, one-click restore) could be delivered
and demonstrated independently before being integrated, which is only
practical under an incremental model.

### Why OOAD for the design approach

The system is modelled entirely as cooperating objects with single
responsibilities — a textbook OOAD structure worth naming explicitly in
the chapter:

- **Models** (data objects): `Snapshot`, `BackupBlock`
- **Services** (behaviour, one responsibility each):
  `BlockSplitterService` (chunk, hash, dedup, encrypt, upload),
  `EntropyService` (ransomware heuristic), `CryptoService` (AES-256-GCM +
  key derivation), `AgentSchedulerService` (scheduling/orchestration),
  `RecoveryService` (restore/decrypt)
- **Providers** (state/coordination between UI and backend):
  `DashboardProvider`, `AuthProvider`
- **Views** (presentation, one per screen/section)

This separation of concerns (model / service / state / view) is itself
worth a short diagram in the chapter — a simple layered box diagram
showing Views depending on Providers, Providers depending on Services,
Services depending on Models, is enough.

---

## 2. System Architecture

**Architectural style: Three-tier Client–Server Architecture**, delivered
as one cross-platform Flutter/Dart codebase with a managed
Backend-as-a-Service (Supabase) as the server tier.

### Tier 1 — Presentation Layer (Client)

One Flutter/Dart codebase compiles to two distinct runtime experiences,
selected at startup by a platform check (`isDesktopAgent`):

- **Windows Desktop Agent**: a background system-tray application running
  on the machine being protected. Watches a chosen folder, encrypts and
  uploads changed files on a schedule, and shows native OS toast
  notifications.
- **Web Console**: a browser-based admin dashboard (any device) for
  monitoring the fleet, browsing backup history, restoring files, and
  reviewing/clearing ransomware alerts.

Both talk to the same backend and the same database — a machine running
the desktop agent and an operator watching the web console see the same
data update in real time.

### Tier 2 — Application / Business Logic Layer

Split between logic that runs **on the client** and logic that runs
**on the server**:

**Client-side services (inside the Flutter app):**
| Service | Responsibility |
|---|---|
| `BlockSplitterService` | Splits files into 4 MB content-addressed blocks; pipeline per block is hash → entropy scan → dedup check → encrypt → upload |
| `EntropyService` | Computes Shannon entropy per block; flags blocks above the anomaly threshold (7.5–7.8 bits/byte) as ransomware-suspicious |
| `CryptoService` | AES-256-GCM encryption; PBKDF2-HMAC-SHA256 key derivation (120,000 iterations) from the user's passphrase; platform-conditional (WebCrypto in the browser, PointyCastle on desktop) so encryption never blocks the UI thread |
| `AgentSchedulerService` | Runs the automatic, interval-based backup cycle on the desktop agent |
| `RecoveryService` | Fetches a snapshot's manifest, downloads/decrypts the referenced blocks, reassembles the original files |

**Server-side logic (Supabase Edge Functions, Deno/TypeScript):**
| Function | Trigger | Responsibility |
|---|---|---|
| `send-quarantine-alert` | Database webhook (`pg_net`) on `INSERT` into `quarantine_alerts` | Emails the alert to the owning user's registered address (falls back to an admin address) and fans it out as a Web Push notification to every subscribed browser |
| `cleanup-orphaned-blocks` | `pg_cron` schedule, nightly at 03:30 UTC | Sweeps `backup_blocks` for rows with `ref_count <= 0` and deletes the matching orphaned storage object |

### Tier 3 — Data Layer

Fully hosted on **Supabase**:

- **PostgreSQL** — relational database, 6 tables, Row-Level Security on
  every table (see Section 3)
- **Supabase Storage** — one private bucket (`blocks`) holding encrypted
  ciphertext blobs, addressed by content hash (`{sha256}.bin`)
- **Supabase Auth** — JWT-based email/password authentication
- **Supabase Realtime** — WebSocket channel streaming live row changes on
  `snapshots` and `backup_blocks` to every connected client
- **pg_net / pg_cron** (Postgres extensions) — let the database itself
  make outbound HTTPS calls and run scheduled jobs, without a separate
  server process

### Network / Communication Summary (for a network diagram)

| Channel | Protocol | Used for |
|---|---|---|
| Client ↔ Supabase (CRUD) | HTTPS REST (PostgREST auto-generated API) | Reading/writing snapshots, blocks, alerts |
| Client ↔ Supabase (live sync) | WebSocket | Realtime dashboard updates |
| Client ↔ Supabase Storage | HTTPS | Encrypted block upload/download |
| Postgres ↔ Edge Function | HTTPS (via `pg_net`, server-to-server) | Triggering alert delivery |
| Edge Function ↔ Browser | Web Push (VAPID / RFC 8291) | Push notification even with the tab closed |
| Edge Function ↔ Resend | HTTPS (Resend email API) | Email alert delivery |

A simple box-and-arrow diagram with these three tiers and the six channels
above is exactly what "system architecture diagram" should show in the
chapter.

---

## 3. Database Schema

Six tables, PostgreSQL, all with Row-Level Security enabled (policy:
any authenticated user has full read/write — a shared-fleet model, not
per-tenant isolation, since a snapshot belongs to a *device*, not an
account).

### `snapshots` — one row per completed backup run
| Column | Type | Notes |
|---|---|---|
| id | text (PK) | e.g. `snap_20260811_142900` |
| device_name | text | machine that produced this backup |
| timestamp | timestamptz | when the run finished |
| started_at | timestamptz | when the run began |
| total_files | int | files processed |
| block_hashes | text[] | manifest — every block this snapshot references |
| status | text | `success` \| `flagged` \| `restoring` |
| logical_bytes | bigint | pre-dedup size |
| bytes_uploaded | bigint | ciphertext bytes actually written |
| duration_ms | bigint | run duration |
| unique_blocks | int | distinct blocks in this run |
| skipped_files | text[] | files that couldn't be read |
| quarantined_paths | text[] | files halted by the ransomware heuristic |
| files | jsonb | optional per-file detail |
| platform / os_version / agent_version | text | provenance |
| restore_requested_at | timestamptz | set when an operator triggers a restore |

### `backup_blocks` — one row per unique content-addressed block (the dedup index)
| Column | Type | Notes |
|---|---|---|
| id | text (PK) | **is** the SHA-256 hash of the plaintext block |
| file_hash | text | same value as id |
| size_bytes | bigint | block size |
| is_quarantined | boolean | true if entropy check flagged it |
| entropy_score | double precision | Shannon entropy, bits/byte |
| created_at | timestamptz | first time this content was seen |
| source_path | text | originating file path |
| device_name | text | originating device |
| ref_count | int | how many snapshots currently reference it (atomic `claim_block()` function) |
| storage_path | text | object key in the `blocks` bucket |
| last_seen_at | timestamptz | most recent dedup hit |

### `quarantine_alerts` — one row per ransomware detection event
| Column | Type | Notes |
|---|---|---|
| id | uuid (PK) | |
| file_hash | text | the flagged block |
| source_path / device_name | text | where it was found |
| size_bytes / entropy_score / threshold / classification | — | detection detail |
| detected_at | timestamptz | |
| resolved | boolean | |
| user_id | uuid (FK → auth.users) | owner, for routing the email alert; nullable |
| notified_at / notification_delivered / notification_provider / notification_error | — | delivery audit trail |

### `push_subscriptions` — Web Push registrations
| Column | Type | Notes |
|---|---|---|
| id | uuid (PK) | |
| endpoint | text (unique) | browser push endpoint URL |
| p256dh / auth | text | VAPID subscription keys |
| created_at | timestamptz | |

### `system_alerts` and `maintenance_runs`
Supporting/audit tables: `system_alerts` generalises alert records beyond
quarantine events; `maintenance_runs` logs each nightly
`cleanup-orphaned-blocks` sweep (rows scanned/deleted, bytes reclaimed,
duration).

### Relationships (for an ER diagram)
- `snapshots.block_hashes[]` → `backup_blocks.id` (many-to-many, via array — a
  snapshot references many blocks; a block is referenced by many snapshots,
  which is the whole point of deduplication)
- `quarantine_alerts.file_hash` → `backup_blocks.id`
- `quarantine_alerts.user_id` → `auth.users.id`
- `push_subscriptions` — independent, no foreign key (any signed-in device
  can subscribe)

---

## 4. Suggested Diagrams for the Chapter

1. **System architecture diagram** — the 3-tier box diagram from Section 2.
2. **Use case diagram** — Actors: *Operator* (uses the web console),
   *Desktop Agent* (automated actor). Use cases: Sign in, Configure watch
   folder, Set passphrase, Run backup (auto), Restore files, Review threat,
   Allow/Delete threat, Receive alert.
3. **Sequence diagram — backup flow**: Agent → BlockSplitterService →
   EntropyService → CryptoService → Supabase Storage → Supabase DB.
4. **Sequence diagram — ransomware detection flow**: EntropyService flags
   block → `quarantine_alerts` insert → DB trigger (`pg_net`) →
   `send-quarantine-alert` edge function → email (Resend) + Web Push fan-out
   → toast/notification shown to every connected operator in real time.
5. **Sequence diagram — restore flow**: Operator picks snapshot → enters
   passphrase → RecoveryService fetches manifest → downloads blocks →
   decrypts → reassembles → saved to disk.
6. **ER diagram** — from Section 3.

---

## 5. System Interfaces (screenshot these — 10 screens)

For each, the chapter should show the screenshot, then 2–4 sentences
describing what it does and what to notice.

### 1. Sign-in / Registration screen
Split layout: a branded marketing panel (product name, tagline, trust
chips — "AES-256", "SOC 2 Type II", "99.99% uptime") beside a plain
email/password form with "Work email" and "Password" fields, a
show/hide-password toggle, "Forgot password?" link, and a toggle between
sign-in and account creation. This is the authentication entry point —
Supabase Auth issues a JWT on success.

### 2. Dashboard — Overview tab
The web console's landing screen after sign-in. Shows: a savings card
(deduplication percentage saved), a freshness card (time since last
backup / RPO status), a threats card (active quarantine count), a stat
strip (totals across the fleet), and a recent-activity table (columns:
COMPUTER, WHEN, FILES, PIECES, SAVED, RESULT) listing the latest backup
runs across every device. Demonstrates real-time monitoring across a
fleet of machines from one screen.

### 3. Restore Files — steps 1 & 2 (choose computer, choose date)
Left panel of the three-step restore workflow. Step 1 is a dropdown of
every device that has ever backed up. Step 2 lists that device's backups
newest-first, each showing a relative date, exact timestamp, file count,
and — if applicable — a status pill ("Threat found" or "Restoring").
Demonstrates point-in-time recovery: any historical snapshot can be
selected, not just the latest.

### 4. Restore Files — step 3 (file tree + restore action)
Right panel: an expandable folder tree of every restorable file in the
selected snapshot, with per-file checkboxes so the operator can restore
everything or a specific subset. A warning banner appears if any files in
that backup were blocked as suspicious and excluded here. A single
circular "Restore" action button triggers the operation.

### 5. Restore confirmation dialog (passphrase entry)
A modal shown before any restore proceeds: summarises what is about to be
restored (file count, device, backup date) and asks for the encryption
passphrase, with an explicit note that it is verified locally and never
sent to the cloud. This is the client-side decryption gate — the server
never sees the plaintext key.

### 6. Restore progress dialog (circular progress ring)
Shown once a restore is confirmed: a circular progress ring in the centre
of the modal showing live percentage and current stage (e.g.
downloading/decrypting/writing), plus a metrics strip (elapsed time,
blocks fetched). Demonstrates the one-click restore objective end to end.

### 7. Threats (Quarantine) tab — all-clear state
Shown when no ransomware-suspicious blocks are currently held: a shield
icon and "No threats detected" message. Establishes the baseline/normal
state of the ransomware-detection feature.

### 8. Threats (Quarantine) tab — threat-found state
Shown when one or more blocks failed the entropy check: each threat is a
card with the file name/path, a randomness meter (0–8 bits/byte scale
with the alert threshold marked), detection metadata (device, size,
time, content fingerprint), and two actions — "Allow" (release it for
upload, for a genuine false positive) and "Delete" (purge the record
permanently). This is the core evidence screen for the ransomware
detection objective.

### 9. Desktop Agent — system tray panel (Windows)
The always-on background agent's own window: current watch folder (with a
native folder picker to change it), encryption passphrase status (set/
change via a dedicated dialog), configurable backup frequency, a live
status indicator, and a collapsible activity log showing recent agent
events. Demonstrates the automatic-backup-scheduler objective running as
a native Windows application, separate from the web console.

### 10. Real-time threat notification (in-app alert)
A banner that appears immediately at the top of the web console the
moment any device's agent quarantines a file — independent of whether the
operator granted browser push permission. Pair this screenshot with one
of an actual native OS push notification (Windows toast or browser
notification) to show the same event reaching the operator through two
channels at once.

---

## 6. Quick Facts Sheet (for filling gaps in the write-up)

- **Language / framework**: Dart, Flutter (single codebase, two build
  targets: Web, Windows)
- **Backend**: Supabase (PostgreSQL, Auth, Storage, Realtime, Edge
  Functions on Deno/TypeScript)
- **Encryption**: AES-256-GCM, PBKDF2-HMAC-SHA256 (120,000 iterations)
- **Deduplication**: content-addressed, SHA-256, 4 MB block size
- **Ransomware detection**: Shannon entropy heuristic, threshold ≈
  7.5–7.8 bits/byte
- **Notification channels**: Web Push (VAPID/RFC 8291), native desktop
  toast (`local_notifier`), email (Resend API)
- **State management**: Provider package (`ChangeNotifier`-based)
- **Testing**: `flutter analyze` (static analysis) + `flutter test`
  (unit tests against local fixtures, no live backend needed)
