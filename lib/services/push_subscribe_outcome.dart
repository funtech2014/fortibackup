/// Result of a [PushService.subscribe] attempt.
///
/// A plain `bool` couldn't distinguish "the browser already has this site
/// permanently blocked" from any other failure - and that distinction
/// matters, because the fix is completely different: a denied permission
/// needs the operator to go into the browser's own site settings, and no
/// amount of retrying the button will ever show the prompt again.
enum PushSubscribeOutcome {
  subscribed,

  /// The browser has this origin's notification permission set to "Block".
  /// `Notification.requestPermission()` resolves to `denied` immediately in
  /// this state - no prompt shows, and nothing in the page can change that.
  permissionDenied,

  /// Push isn't available at all (not a browser, or an old one).
  unsupported,

  /// Registration, subscription or the Supabase write failed for some other
  /// reason - network issue, misconfigured VAPID key, etc.
  failed,
}
