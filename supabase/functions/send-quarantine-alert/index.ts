// Fans a new quarantine row out to the alert log and the security admin.
//
// Invoked by a Database Webhook (see
// supabase/migrations/0002_edge_triggers.sql) the moment the agent inserts
// into `quarantine_alerts`, before any ciphertext is committed. Ported from
// the Firebase `onQuarantineAlert` Cloud Function - same severity split,
// same email template, same "log first, email second, stamp the outcome
// third" order so the incident is never silently dropped.

import { createClient } from "jsr:@supabase/supabase-js@2";
import {
  escapeHtml,
  formatBytes,
  logMailResult,
  sendSecurityAlertEmail,
} from "../_shared/mailer.ts";
import { sendQuarantinePush } from "../_shared/push.ts";

const SYSTEM_ALERTS = "system_alerts";
const CRITICAL_ENTROPY = 7.9;

interface WebhookPayload {
  type: "INSERT" | "UPDATE" | "DELETE";
  table: string;
  record: Record<string, unknown>;
}

interface QuarantineAlert {
  id: string;
  userId: string;
  deviceName: string;
  sourcePath: string;
  fileHash: string;
  entropyScore: number;
  threshold: number;
  classification: string;
  sizeBytes: number;
  detectedAt: string | null;
}

Deno.serve(async (req) => {
  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  let payload: WebhookPayload;
  try {
    payload = await req.json();
  } catch {
    return new Response("Invalid JSON body", { status: 400 });
  }

  const alert = readQuarantineAlert(payload.record);
  const severity = alert.entropyScore >= CRITICAL_ENTROPY ? "critical" : "high";

  console.error("Ransomware signature quarantined", {
    alertId: alert.id,
    deviceName: alert.deviceName,
    sourcePath: alert.sourcePath,
    fileHash: alert.fileHash,
    entropyScore: alert.entropyScore,
  });

  // 1. System alert log, written first so the console reflects the incident
  //    even if the mail provider is unreachable.
  await writeSystemAlert(supabase, alert, severity);

  // 2. Email whoever owns this alert - the account the agent was signed in
  //    as when it raised it - falling back to the admin address only when
  //    the owner cannot be resolved.
  const owner = await resolveOwnerEmail(supabase, alert.userId);
  const mail = await sendSecurityAlertEmail(
    buildAlertEmail(alert, severity),
    owner == null ? <string[]> [] : <string[]> [owner],
  );
  logMailResult(`send-quarantine-alert(${alert.id})`, mail);

  // 3. Push to every subscribed browser and the resident desktop tray agent
  //    (which watches quarantine_alerts directly via Realtime, not this
  //    function - this step is for web tabs that may be fully closed).
  const push = await sendQuarantinePush(supabase, {
    title: `Ransomware signature blocked on ${alert.deviceName}`,
    body: `${shortHash(alert.fileHash)} scored ${alert.entropyScore.toFixed(2)} ` +
      "bits/byte and was never committed to storage.",
    url: "/",
  });
  console.log(`send-quarantine-alert(${alert.id}): push sent=${push.sent} pruned=${push.pruned}`);

  // 4. Record the delivery outcome on the alert itself, so an operator can
  //    tell "nobody was told" apart from "nobody acted".
  const { error } = await supabase
    .from("quarantine_alerts")
    .update({
      severity,
      notified_at: new Date().toISOString(),
      notification_delivered: mail.delivered,
      notification_provider: mail.delivered ? mail.provider : null,
      notification_error: mail.delivered ? null : mail.reason,
    })
    .eq("id", alert.id);

  if (error) {
    console.warn(`Could not stamp alert ${alert.id} with mail outcome`, error);
  }

  return new Response(JSON.stringify({ ok: true }), {
    headers: { "Content-Type": "application/json" },
  });
});

function readQuarantineAlert(data: Record<string, unknown>): QuarantineAlert {
  return {
    id: asString(data.id),
    userId: asString(data.user_id),
    deviceName: asString(data.device_name) || "Unknown device",
    sourcePath: asString(data.source_path) || "(path not recorded)",
    fileHash: asString(data.file_hash) || "(hash not recorded)",
    entropyScore: asNumber(data.entropy_score),
    threshold: asNumber(data.threshold, 7.5),
    classification: asString(data.classification) || "high-entropy block",
    sizeBytes: asNumber(data.size_bytes),
    detectedAt: typeof data.detected_at === "string" ? data.detected_at : null,
  };
}

function asString(value: unknown): string {
  return typeof value === "string" ? value : "";
}

/**
 * Registered email of the account that raised the alert.
 *
 * Needs the service-role key, since reading `auth.users` is privileged.
 * Returns null when there is no owner (a service-role insert, or a row from
 * before `user_id` existed), which the caller treats as "use the admin
 * fallback" rather than "drop the alert".
 */
// deno-lint-ignore no-explicit-any
async function resolveOwnerEmail(
  supabase: any,
  userId: string,
): Promise<string | null> {
  if (!userId) return null;
  try {
    const { data, error } = await supabase.auth.admin.getUserById(userId);
    if (error) {
      console.warn(`Could not look up owner ${userId}`, error);
      return null;
    }
    const email = data?.user?.email;
    return typeof email === "string" && email.length > 0 ? email : null;
  } catch (err) {
    console.warn(`Owner lookup threw for ${userId}`, err);
    return null;
  }
}

function asNumber(value: unknown, fallback = 0): number {
  return typeof value === "number" && Number.isFinite(value) ? value : fallback;
}

// deno-lint-ignore no-explicit-any
async function writeSystemAlert(
  supabase: any,
  alert: QuarantineAlert,
  severity: string,
): Promise<void> {
  const { error } = await supabase.from(SYSTEM_ALERTS).upsert({
    id: alert.id,
    type: "ransomware_quarantine",
    severity,
    title: `Ransomware signature blocked on ${alert.deviceName}`,
    message:
      `Block ${shortHash(alert.fileHash)} from ${alert.sourcePath} scored ` +
      `${alert.entropyScore.toFixed(2)} bits/byte (threshold ` +
      `${alert.threshold.toFixed(1)}) and was never committed to storage.`,
    device_name: alert.deviceName,
    source_path: alert.sourcePath,
    file_hash: alert.fileHash,
    entropy_score: alert.entropyScore,
    classification: alert.classification,
    quarantine_alert_id: alert.id,
    acknowledged: false,
  });

  if (error) {
    console.error(`Failed to write system alert for ${alert.id}`, error);
  }
}

function buildAlertEmail(alert: QuarantineAlert, severity: string) {
  const detected = alert.detectedAt ?? new Date().toISOString();
  const entropy = `${alert.entropyScore.toFixed(3)} / 8.000 bits per byte`;
  const size = formatBytes(alert.sizeBytes);

  const subject =
    `[FortiBackup ${severity.toUpperCase()}] Ransomware signature blocked on ` +
    alert.deviceName;

  const rows: Array<[string, string]> = [
    ["Device", alert.deviceName],
    ["File path", alert.sourcePath],
    ["Block hash (SHA-256)", alert.fileHash],
    ["Entropy score", entropy],
    ["Threshold", `${alert.threshold.toFixed(1)} bits per byte`],
    ["Classification", alert.classification],
    ["Block size", size],
    ["Detected at", detected],
  ];

  const text = [
    "FortiBackup blocked a suspected ransomware-encrypted block.",
    "",
    ...rows.map(([label, value]) => `${label}: ${value}`),
    "",
    "The block was NOT written to cold storage, so existing restore points",
    "remain clean. Isolate the device and review recent snapshots before",
    "releasing the block from quarantine.",
  ].join("\n");

  const html = `<!doctype html>
<html>
  <body style="margin:0;padding:24px;background:#080b10;font-family:Segoe UI,Arial,sans-serif;color:#e6edf6;">
    <div style="max-width:640px;margin:0 auto;background:#0f141c;border:1px solid #232c3a;border-radius:14px;overflow:hidden;">
      <div style="padding:18px 22px;background:#161d27;border-bottom:1px solid #232c3a;">
        <div style="font-size:11px;letter-spacing:.9px;font-weight:700;color:#ff5c5c;">
          ${escapeHtml(severity.toUpperCase())} &middot; RANSOMWARE SIGNATURE BLOCKED
        </div>
        <div style="font-size:17px;font-weight:600;margin-top:6px;">
          ${escapeHtml(alert.deviceName)}
        </div>
      </div>
      <div style="padding:22px;">
        <p style="margin:0 0 18px;font-size:13.5px;color:#8b98ab;line-height:1.6;">
          A block tripped the entropy heuristic and was refused before upload.
          Cold storage is unchanged and existing restore points remain clean.
        </p>
        <table style="width:100%;border-collapse:collapse;font-size:13px;">
          ${
    rows
      .map(
        ([label, value]) => `<tr>
            <td style="padding:9px 0;color:#5c6878;width:38%;border-bottom:1px solid #1b222d;">${
          escapeHtml(label)
        }</td>
            <td style="padding:9px 0;color:#e6edf6;font-family:Consolas,monospace;word-break:break-all;border-bottom:1px solid #1b222d;">${
          escapeHtml(value)
        }</td>
          </tr>`,
      )
      .join("")
  }
        </table>
        <p style="margin:20px 0 0;font-size:12.5px;color:#ffb020;line-height:1.6;">
          Recommended: isolate ${
    escapeHtml(alert.deviceName)
  } from the network and review its
          recent snapshots before releasing this block from quarantine.
        </p>
      </div>
    </div>
  </body>
</html>`;

  return { subject, html, text };
}

function shortHash(hash: string): string {
  return hash.length <= 12 ? hash : `${hash.slice(0, 12)}…`;
}
