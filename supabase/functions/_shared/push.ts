// Web Push fan-out, shared by any edge function that needs to notify every
// subscribed browser. `npm:web-push` does the RFC 8291 payload encryption -
// nothing here hand-rolls crypto.

import webpush from "npm:web-push@3";

export interface PushPayload {
  title: string;
  body: string;
  url?: string;
}

export interface PushResult {
  sent: number;
  pruned: number;
}

/**
 * Sends `payload` to every row in `push_subscriptions`.
 *
 * A subscription the browser has revoked responds 404/410 - that's expected
 * churn (tab closed for good, permission revoked, browser data cleared), not
 * a failure, so it's pruned rather than logged as an error. Any other
 * failure is logged and left in place for the next alert to retry.
 */
// deno-lint-ignore no-explicit-any
export async function sendQuarantinePush(
  supabase: any,
  payload: PushPayload,
): Promise<PushResult> {
  const publicKey = Deno.env.get("VAPID_PUBLIC_KEY");
  const privateKey = Deno.env.get("VAPID_PRIVATE_KEY");
  const subject = Deno.env.get("VAPID_SUBJECT");

  if (!publicKey || !privateKey || !subject) {
    console.warn(
      "sendQuarantinePush: VAPID_PUBLIC_KEY/VAPID_PRIVATE_KEY/VAPID_SUBJECT not set, skipping web push",
    );
    return { sent: 0, pruned: 0 };
  }

  webpush.setVapidDetails(subject, publicKey, privateKey);

  const { data: subs, error } = await supabase
    .from("push_subscriptions")
    .select("id, endpoint, p256dh, auth");

  if (error) {
    console.error("sendQuarantinePush: could not read push_subscriptions", error);
    return { sent: 0, pruned: 0 };
  }

  let sent = 0;
  let pruned = 0;
  const body = JSON.stringify(payload);

  for (const sub of subs ?? []) {
    try {
      await webpush.sendNotification(
        { endpoint: sub.endpoint, keys: { p256dh: sub.p256dh, auth: sub.auth } },
        body,
      );
      sent++;
    } catch (err) {
      const statusCode = (err as { statusCode?: number }).statusCode;
      if (statusCode === 404 || statusCode === 410) {
        await supabase.from("push_subscriptions").delete().eq("id", sub.id);
        pruned++;
      } else {
        console.warn(`sendQuarantinePush: failed for subscription ${sub.id}`, err);
      }
    }
  }

  return { sent, pruned };
}
