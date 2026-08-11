// Transactional email over an HTTP API, shared by the edge functions.
//
// Resend and SendGrid are both supported because the deployment target is
// not fixed; whichever secret is present wins. Ported from the old Firebase
// Cloud Functions project's `functions/src/mailer.ts` - same providers, same
// HTTP calls, just Deno's built-in `fetch` and `Deno.env.get` instead of
// Node's `fetch` polyfill and `firebase-functions/params`.

export interface EmailMessage {
  subject: string;
  html: string;
  text: string;
}

export type MailResult =
  | { delivered: true; provider: "resend" | "sendgrid"; recipients: string[] }
  | { delivered: false; reason: string };

/** Fallback recipients, used only when the alert has no resolvable owner. */
export function adminRecipients(): string[] {
  return (Deno.env.get("SECURITY_ADMIN_EMAIL") ?? "")
    .split(",")
    .map((address) => address.trim())
    .filter((address) => address.length > 0);
}

/**
 * Sends `message` to `to`, or to the configured admin fallback when `to` is
 * empty.
 *
 * Never throws: a failed alert email must not fail the whole webhook
 * delivery, since Supabase would otherwise retry and re-run work that
 * already succeeded. The outcome is returned so the caller can record it on
 * the alert row instead.
 */
export async function sendSecurityAlertEmail(
  message: EmailMessage,
  to: string[] = [],
): Promise<MailResult> {
  const recipients = to.length > 0 ? to : adminRecipients();
  if (recipients.length === 0) {
    return {
      delivered: false,
      reason:
        "No recipient: the alert has no owner and SECURITY_ADMIN_EMAIL is unset.",
    };
  }

  const from = Deno.env.get("ALERT_FROM_EMAIL") ??
    "FortiBackup Alerts <alerts@fortibackup.io>";

  const resendKey = Deno.env.get("RESEND_API_KEY") ?? "";
  if (resendKey) {
    return sendViaResend(resendKey, from, recipients, message);
  }

  const sendgridKey = Deno.env.get("SENDGRID_API_KEY") ?? "";
  if (sendgridKey) {
    return sendViaSendgrid(sendgridKey, from, recipients, message);
  }

  return {
    delivered: false,
    reason:
      "Neither RESEND_API_KEY nor SENDGRID_API_KEY is set; alert email skipped.",
  };
}

async function sendViaResend(
  apiKey: string,
  from: string,
  recipients: string[],
  message: EmailMessage,
): Promise<MailResult> {
  try {
    const response = await postJson(
      "https://api.resend.com/emails",
      { Authorization: `Bearer ${apiKey}` },
      {
        from,
        to: recipients,
        subject: message.subject,
        html: message.html,
        text: message.text,
        headers: { "X-Entity-Ref-ID": `fortibackup-${Date.now()}` },
      },
    );

    if (!response.ok) {
      return {
        delivered: false,
        reason: `Resend responded ${response.status}: ${response.body}`,
      };
    }
    return { delivered: true, provider: "resend", recipients };
  } catch (error) {
    return { delivered: false, reason: `Resend request failed: ${error}` };
  }
}

async function sendViaSendgrid(
  apiKey: string,
  from: string,
  recipients: string[],
  message: EmailMessage,
): Promise<MailResult> {
  const match = from.match(/^\s*(.*?)\s*<(.+)>\s*$/);
  const sender = match
    ? { name: match[1], email: match[2] }
    : { email: from.trim() };

  try {
    const response = await postJson(
      "https://api.sendgrid.com/v3/mail/send",
      { Authorization: `Bearer ${apiKey}` },
      {
        personalizations: [{ to: recipients.map((email) => ({ email })) }],
        from: sender,
        subject: message.subject,
        content: [
          { type: "text/plain", value: message.text },
          { type: "text/html", value: message.html },
        ],
      },
    );

    if (!response.ok) {
      return {
        delivered: false,
        reason: `SendGrid responded ${response.status}: ${response.body}`,
      };
    }
    return { delivered: true, provider: "sendgrid", recipients };
  } catch (error) {
    return { delivered: false, reason: `SendGrid request failed: ${error}` };
  }
}

interface PostResult {
  ok: boolean;
  status: number;
  body: string;
}

async function postJson(
  url: string,
  headers: Record<string, string>,
  payload: unknown,
  timeoutMs = 10000,
): Promise<PostResult> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);

  try {
    const response = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json", ...headers },
      body: JSON.stringify(payload),
      signal: controller.signal,
    });

    const body = await response.text().catch(() => "");
    return { ok: response.ok, status: response.status, body: body.slice(0, 500) };
  } finally {
    clearTimeout(timer);
  }
}

/** Escapes interpolated values so a hostile file path cannot inject markup. */
export function escapeHtml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function logMailResult(context: string, result: MailResult): void {
  if (result.delivered) {
    console.log(`${context}: alert emailed via ${result.provider}`, result.recipients);
  } else {
    console.warn(`${context}: alert email not delivered - ${result.reason}`);
  }
}

export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB", "PB"];
  let value = bytes;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return `${value.toFixed(unit === 0 ? 0 : 1)} ${units[unit]}`;
}
