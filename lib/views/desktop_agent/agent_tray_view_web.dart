import 'package:flutter/material.dart';

/// Web build of the desktop agent view. Never actually shown - `main.dart`'s
/// `_RootGate` only mounts [AgentTrayView] when `isDesktopAgent` is true,
/// which is never true on web - this exists purely so the conditional export
/// in `agent_tray_view.dart` has something to resolve to on this platform.
class AgentTrayView extends StatelessWidget {
  const AgentTrayView({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
