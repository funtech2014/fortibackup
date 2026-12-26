/// Platform router for Web Push subscription management.
///
/// The real implementation needs `dart:js_interop` bindings to the browser's
/// ServiceWorker/PushManager/Notification APIs, none of which exist outside
/// a browser. Same conditional-export pattern as `crypto_platform.dart` and
/// `views/desktop_agent/agent_tray_view.dart`.
library;

export 'push_service_stub.dart'
    if (dart.library.js_interop) 'push_service_web.dart';
export 'push_subscribe_outcome.dart';
