import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../push_options.dart';
import 'push_subscribe_outcome.dart';

/// Registers `web/push-sw.js` at a narrow, explicit scope so it cannot
/// collide with Flutter's own auto-generated caching service worker at
/// scope `/` - a push-only worker doesn't need to control page fetches, so
/// giving it a scope no page actually lives under is a safe, standard way to
/// run two independent service workers on one origin.
const String _swUrl = '/push-sw.js';
const String _swScope = '/push-notifications/';

/// Manages the browser's Web Push subscription and mirrors it into
/// `push_subscriptions`, which `send-quarantine-alert` fans out to.
class PushService {
  const PushService._();

  static Future<bool> isSubscribed() async {
    try {
      final _ServiceWorkerRegistration? reg = await _getRegistration();
      if (reg == null) return false;
      final _PushSubscription? sub = await reg.pushManager
          .getSubscription()
          .toDart;
      return sub != null;
    } catch (_) {
      return false;
    }
  }

  /// Registers the service worker, requests permission, subscribes, and
  /// upserts the subscription into Supabase.
  ///
  /// Distinguishes a denied permission from every other failure, because the
  /// fix is different: once a browser has this origin's notifications set to
  /// "Block", `Notification.requestPermission()` resolves to `denied`
  /// instantly with no prompt shown, forever - retrying from inside the page
  /// can never undo that. Only the browser's own site settings can.
  static Future<PushSubscribeOutcome> subscribe() async {
    // Ask first, rather than let a doomed requestPermission() call stand in
    // for it - a prior explicit "Block" is a stable, queryable state.
    if (_notificationClass.permission == 'denied') {
      return PushSubscribeOutcome.permissionDenied;
    }

    try {
      final JSString permissionJS = await _notificationClass
          .requestPermission()
          .toDart;
      final String permission = permissionJS.toDart;
      if (permission == 'denied') return PushSubscribeOutcome.permissionDenied;
      if (permission != 'granted') return PushSubscribeOutcome.failed;

      final _ServiceWorkerRegistration reg = await _serviceWorkerContainer
          .register(_swUrl, _RegisterOptions(scope: _swScope))
          .toDart;

      final Uint8List keyBytes = _urlBase64ToBytes(
        PushCredentials.vapidPublicKey,
      );

      final _PushSubscription? sub = await reg.pushManager
          .subscribe(
            _SubscribeOptions(
              userVisibleOnly: true,
              applicationServerKey: keyBytes.toJS,
            ),
          )
          .toDart;
      if (sub == null) return PushSubscribeOutcome.failed;

      final _SubscriptionJSON json = sub.toJSON();
      await Supabase.instance.client.from('push_subscriptions').upsert(
        <String, Object?>{
          'endpoint': json.endpoint,
          'p256dh': json.keys.p256dh,
          'auth': json.keys.auth,
        },
        onConflict: 'endpoint',
      );
      return PushSubscribeOutcome.subscribed;
    } catch (_) {
      return PushSubscribeOutcome.failed;
    }
  }

  static Future<void> unsubscribe() async {
    try {
      final _ServiceWorkerRegistration? reg = await _getRegistration();
      if (reg == null) return;

      final _PushSubscription? sub = await reg.pushManager
          .getSubscription()
          .toDart;
      if (sub == null) return;

      final String endpoint = sub.toJSON().endpoint;
      await sub.unsubscribe().toDart;
      await Supabase.instance.client
          .from('push_subscriptions')
          .delete()
          .eq('endpoint', endpoint);
    } catch (_) {
      // Best-effort: an operator toggling this off should never see a crash.
    }
  }

  static Future<_ServiceWorkerRegistration?> _getRegistration() async {
    return _serviceWorkerContainer.getRegistration(_swScope).toDart;
  }
}

/// Base64url (no padding) -> raw bytes, the encoding VAPID keys use.
Uint8List _urlBase64ToBytes(String encoded) {
  final String padded = encoded.padRight((encoded.length + 3) ~/ 4 * 4, '=');
  return base64Url.decode(padded);
}

// ---------------------------------------------------------------------------
// dart:js_interop bindings. Minimal hand-rolled surface (same approach as
// crypto_platform_web.dart) rather than a full package, so the exact shape
// is pinned here and cannot shift under a package upgrade.
// ---------------------------------------------------------------------------

@JS('navigator.serviceWorker')
external _ServiceWorkerContainer get _serviceWorkerContainer;

@JS('Notification')
external _NotificationClass get _notificationClass;

extension type _NotificationClass._(JSObject _) implements JSObject {
  external JSPromise<JSString> requestPermission();

  /// 'default' (never asked), 'granted', or 'denied'.
  external String get permission;
}

extension type _ServiceWorkerContainer._(JSObject _) implements JSObject {
  external JSPromise<_ServiceWorkerRegistration> register(
    String scriptURL,
    JSObject options,
  );

  external JSPromise<_ServiceWorkerRegistration?> getRegistration(String scope);
}

extension type _ServiceWorkerRegistration._(JSObject _) implements JSObject {
  external _PushManager get pushManager;
}

extension type _PushManager._(JSObject _) implements JSObject {
  external JSPromise<_PushSubscription?> subscribe(JSObject options);
  external JSPromise<_PushSubscription?> getSubscription();
}

extension type _PushSubscription._(JSObject _) implements JSObject {
  external _SubscriptionJSON toJSON();
  external JSPromise<JSBoolean> unsubscribe();
}

extension type _SubscriptionJSON._(JSObject _) implements JSObject {
  external String get endpoint;
  external _SubscriptionKeys get keys;
}

extension type _SubscriptionKeys._(JSObject _) implements JSObject {
  external String get p256dh;
  external String get auth;
}

extension type _RegisterOptions._(JSObject _) implements JSObject {
  external factory _RegisterOptions({String scope});
}

extension type _SubscribeOptions._(JSObject _) implements JSObject {
  external factory _SubscribeOptions({
    bool userVisibleOnly,
    JSUint8Array applicationServerKey,
  });
}
