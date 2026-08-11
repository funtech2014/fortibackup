/// Platform router for the desktop agent's tray popover.
///
/// The real implementation drives `AgentController`, which pulls in
/// `dart:io` (file watching, `Platform`) transitively through
/// `AgentSchedulerService`. That fails to compile for web, so this file
/// swaps in a trivial stub there instead - `main.dart` only ever mounts it
/// when `isDesktopAgent` is true, but the whole app is still compiled for
/// every target, so both branches must at least type-check. Same pattern as
/// `services/file_saver.dart`.
library;

export 'agent_tray_view_desktop.dart'
    if (dart.library.js_interop) 'agent_tray_view_web.dart';
