/// Web Push (VAPID) configuration.
///
/// Only the *public* key lives here - it identifies this app to the push
/// service the same way the Supabase anon key identifies the app to
/// Supabase, and is safe to ship in client code. The private key never
/// leaves Supabase's secrets store; it's only used server-side by the
/// `send-quarantine-alert` edge function to sign outgoing pushes.
class PushCredentials {
  const PushCredentials._();

  static const String vapidPublicKey =
      'BAs3WeSpH_034d2U8gG-zwHYyf5uO_of-Q9TJL-hKW6Le7_dkv2mAunq9GqzXMUpJBNq-RxzJfctL4QwZ5Uqsj0';
}
