import 'push_subscribe_outcome.dart';

/// Non-web fallback. Push notifications are a browser-only mechanism; on
/// every other platform this just reports itself as unsupported so the UI
/// can hide or disable the toggle rather than crash.
class PushService {
  const PushService._();

  static Future<bool> isSubscribed() async => false;

  static Future<PushSubscribeOutcome> subscribe() async =>
      PushSubscribeOutcome.unsupported;

  static Future<void> unsubscribe() async {}
}
