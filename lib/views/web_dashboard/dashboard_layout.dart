import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/auth_provider.dart';
import '../../providers/dashboard_provider.dart';
import '../../services/push_service.dart';
import '../../theme/app_theme.dart';
import '../widgets/top_toast.dart';
import 'overview_tab.dart';
import 'quarantine_tab.dart';
import 'restore_tab.dart';

/// Sections of the web console, in sidebar order.
///
/// [label] leads with plain English and [hint] carries the precise term, so
/// nothing in the nav reads as jargon and nothing is long enough to get
/// truncated to an unreadable "Point…".
enum ConsoleSection {
  overview(
    'Overview',
    'fleet health',
    Icons.space_dashboard_outlined,
    Icons.space_dashboard,
  ),
  restore(
    'Restore Files',
    'point-in-time recovery',
    Icons.restore_outlined,
    Icons.restore,
  ),
  quarantine(
    'Threats',
    'quarantine & alerts',
    Icons.shield_outlined,
    Icons.shield,
  );

  const ConsoleSection(this.label, this.hint, this.icon, this.activeIcon);

  final String label;
  final String hint;
  final IconData icon;
  final IconData activeIcon;
}

/// Chrome for the web admin console: persistent sidebar on wide viewports,
/// a drawer on narrow ones.
class DashboardLayout extends StatefulWidget {
  const DashboardLayout({super.key});

  /// Below this width the sidebar shows icons only.
  static const double kSidebarBreakpoint = 1180;

  /// Below this the sidebar collapses into a drawer.
  static const double kRailBreakpoint = 860;

  @override
  State<DashboardLayout> createState() => _DashboardLayoutState();
}

class _DashboardLayoutState extends State<DashboardLayout> {
  ConsoleSection _section = ConsoleSection.overview;
  StreamSubscription<Map<String, dynamic>>? _alertSub;

  @override
  void initState() {
    super.initState();
    // In-app fallback: fires regardless of whether the operator ever granted
    // the browser's push permission, so the alert is never silent even on a
    // tab that hasn't opted into notifications.
    _alertSub = context.read<DashboardProvider>().newQuarantineAlerts.listen(
      _onNewAlert,
    );
  }

  @override
  void dispose() {
    _alertSub?.cancel();
    super.dispose();
  }

  void _onNewAlert(Map<String, dynamic> row) {
    if (!mounted) return;
    final String device = (row['device_name'] as String?) ?? 'Unknown device';
    final String path = (row['source_path'] as String?) ?? '';
    showTopToast(
      context,
      title: 'Suspicious file blocked on $device',
      message: path.isEmpty ? null : _fileName(path),
      icon: Icons.gpp_bad_outlined,
      color: FortiColors.danger,
    );
  }

  static String _fileName(String path) {
    final List<String> parts = path.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? path : parts.last;
  }

  void _select(ConsoleSection section) {
    setState(() => _section = section);
    // Close the drawer if it is what triggered the change.
    final NavigatorState navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
  }

  Widget get _body => switch (_section) {
    ConsoleSection.overview => const OverviewTab(),
    ConsoleSection.restore => const RestoreTab(),
    ConsoleSection.quarantine => const QuarantineTab(),
  };

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final bool expanded = width >= DashboardLayout.kSidebarBreakpoint;
        final bool showSidebar = width >= DashboardLayout.kRailBreakpoint;

        return Scaffold(
          drawer: showSidebar
              ? null
              : Drawer(
                  backgroundColor: FortiColors.surfaceLow,
                  child: _Sidebar(
                    selected: _section,
                    onSelect: _select,
                    expanded: true,
                  ),
                ),
          appBar: showSidebar
              ? null
              : AppBar(
                  title: Text(_section.label),
                  actions: const <Widget>[
                    _PushToggleButton(),
                    SizedBox(width: 8),
                  ],
                ),
          body: SafeArea(
            child: Row(
              children: <Widget>[
                if (showSidebar)
                  _Sidebar(
                    selected: _section,
                    onSelect: _select,
                    expanded: expanded,
                  ),
                Expanded(
                  child: Column(
                    children: <Widget>[
                      if (showSidebar) _TopBar(section: _section),
                      const _BackendStatusBanner(),
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          child: KeyedSubtree(
                            key: ValueKey<ConsoleSection>(_section),
                            child: _body,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.selected,
    required this.onSelect,
    required this.expanded,
  });

  final ConsoleSection selected;
  final ValueChanged<ConsoleSection> onSelect;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final DashboardProvider dash = context.watch<DashboardProvider>();

    return Container(
      width: expanded ? 284 : 88,
      decoration: const BoxDecoration(
        color: FortiColors.surfaceLow,
        border: Border(right: BorderSide(color: FortiColors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.fromLTRB(expanded ? 22 : 23, 26, 22, 26),
            child: Row(
              mainAxisAlignment: expanded
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: <Widget>[
                const IconBadge(
                  icon: Icons.shield_moon_outlined,
                  color: FortiColors.accent,
                  size: 42,
                  gradient: true,
                ),
                if (expanded) ...<Widget>[
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'FortiBackup',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                            color: FortiColors.textPrimary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          'Secure Cloud Backup',
                          style: TextStyle(
                            fontSize: 11,
                            color: FortiColors.textMuted,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (expanded)
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: SectionLabel('Monitoring'),
            ),
          for (final ConsoleSection section in ConsoleSection.values)
            _NavItem(
              section: section,
              selected: section == selected,
              expanded: expanded,
              badgeCount: section == ConsoleSection.quarantine
                  ? dash.activeAlertsCount
                  : 0,
              onTap: () => onSelect(section),
            ),
          const Spacer(),
          if (expanded) const _ProtectionSummary(),
          const Divider(),
          _AccountTile(expanded: expanded),
        ],
      ),
    );
  }
}

/// Small reassurance panel at the foot of the sidebar - states the guarantee
/// the whole product rests on, in plain language.
class _ProtectionSummary extends StatelessWidget {
  const _ProtectionSummary();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
      child: GlassCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(
                  Icons.lock_outline,
                  size: 15,
                  color: FortiColors.accent,
                ),
                const SizedBox(width: 8),
                Text(
                  'End-to-end encrypted',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: FortiColors.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Files are locked with AES-256 on your computer before upload. '
              'Only you hold the passphrase.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.5,
                color: FortiColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.section,
    required this.selected,
    required this.expanded,
    required this.onTap,
    this.badgeCount = 0,
  });

  final ConsoleSection section;
  final bool selected;
  final bool expanded;
  final VoidCallback onTap;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final Color fg = selected ? FortiColors.accent : FortiColors.textSecondary;

    final Widget content = AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      margin: EdgeInsets.symmetric(horizontal: expanded ? 14 : 16, vertical: 3),
      padding: EdgeInsets.symmetric(
        horizontal: expanded ? 14 : 0,
        vertical: 13,
      ),
      decoration: BoxDecoration(
        gradient: selected
            ? LinearGradient(
                colors: <Color>[
                  FortiColors.accent.withValues(alpha: 0.16),
                  FortiColors.accentAlt.withValues(alpha: 0.07),
                ],
              )
            : null,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: selected
              ? FortiColors.accent.withValues(alpha: 0.32)
              : Colors.transparent,
        ),
      ),
      child: Row(
        mainAxisAlignment: expanded
            ? MainAxisAlignment.start
            : MainAxisAlignment.center,
        children: <Widget>[
          Icon(
            selected ? section.activeIcon : section.icon,
            size: 21,
            color: fg,
          ),
          if (expanded) ...<Widget>[
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    section.label,
                    style: TextStyle(
                      color: selected
                          ? FortiColors.textPrimary
                          : FortiColors.textSecondary,
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                    softWrap: false,
                    overflow: TextOverflow.fade,
                  ),
                  const SizedBox(height: 1),
                  Text(
                    section.hint,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: FortiColors.textMuted,
                    ),
                    softWrap: false,
                    overflow: TextOverflow.fade,
                  ),
                ],
              ),
            ),
            if (badgeCount > 0)
              StatusPill(
                label: '$badgeCount',
                color: FortiColors.danger,
                dense: true,
              ),
          ],
        ],
      ),
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(13),
        child: expanded
            ? content
            : Tooltip(message: section.label, child: content),
      ),
    );
  }
}

class _AccountTile extends StatelessWidget {
  const _AccountTile({required this.expanded});

  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final AuthProvider auth = context.watch<AuthProvider>();

    final Widget avatar = Container(
      height: 36,
      width: 36,
      decoration: BoxDecoration(
        gradient: FortiGradients.brand,
        borderRadius: BorderRadius.circular(11),
      ),
      alignment: Alignment.center,
      child: Text(
        auth.initials,
        style: const TextStyle(
          color: Color(0xFF00201C),
          fontSize: 12.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );

    if (!expanded) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Tooltip(
          message: '${auth.displayEmail}\nSign out',
          child: IconButton(onPressed: auth.signOut, icon: avatar),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 10, 18),
      child: Row(
        children: <Widget>[
          avatar,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  auth.displayName,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: FortiColors.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  auth.displayEmail,
                  style: const TextStyle(
                    fontSize: 11,
                    color: FortiColors.textMuted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: auth.signOut,
            tooltip: 'Sign out',
            icon: const Icon(Icons.logout, size: 18),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.section});

  final ConsoleSection section;

  @override
  Widget build(BuildContext context) {
    final DashboardProvider dash = context.watch<DashboardProvider>();
    final bool healthy = dash.isWithinRpo;

    return Container(
      padding: const EdgeInsets.fromLTRB(34, 24, 28, 24),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: FortiColors.border)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      section.label,
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(width: 14),
                    if (dash.isLoading)
                      const SizedBox(
                        height: 15,
                        width: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  section.hint,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: FortiColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          StatusPill(
            label: healthy ? 'Backups up to date' : 'Backup overdue',
            color: healthy ? FortiColors.success : FortiColors.warning,
            icon: healthy
                ? Icons.check_circle_outline
                : Icons.warning_amber_outlined,
          ),
          const SizedBox(width: 14),
          IconButton(
            onPressed: dash.refresh,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh, size: 20),
          ),
          const _PushToggleButton(),
        ],
      ),
    );
  }
}

/// Toggles the browser's Web Push subscription for quarantine alerts. A
/// no-op everywhere except a real browser - `PushService`'s stub returns
/// false/does nothing on every other platform, which reads here as "stays
/// off, tapping it does nothing useful" rather than a crash.
class _PushToggleButton extends StatefulWidget {
  const _PushToggleButton();

  @override
  State<_PushToggleButton> createState() => _PushToggleButtonState();
}

class _PushToggleButtonState extends State<_PushToggleButton> {
  bool _subscribed = false;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final bool subscribed = await PushService.isSubscribed();
    if (!mounted) return;
    setState(() {
      _subscribed = subscribed;
      _busy = false;
    });
  }

  Future<void> _toggle() async {
    setState(() => _busy = true);

    if (_subscribed) {
      await PushService.unsubscribe();
    } else {
      final PushSubscribeOutcome outcome = await PushService.subscribe();
      if (mounted && outcome != PushSubscribeOutcome.subscribed) {
        ScaffoldMessenger.of(context).showSnackBar(_snackBarFor(outcome));
      }
    }
    await _refresh();
  }

  SnackBar _snackBarFor(PushSubscribeOutcome outcome) {
    return switch (outcome) {
      // Once a browser has this site set to "Block", no amount of retrying
      // from in here will ever show the prompt again - only the browser's
      // own site settings can undo that, so say so instead of "try again".
      PushSubscribeOutcome.permissionDenied => SnackBar(
        content: const Text(
          "Notifications are blocked for this site in your browser. Click "
          'the icon left of the address bar (or open your browser\'s site '
          'settings) and set Notifications to Allow, then try again.',
        ),
        backgroundColor: FortiColors.warning,
        duration: const Duration(seconds: 8),
      ),
      PushSubscribeOutcome.unsupported => const SnackBar(
        content: Text(
          "This browser doesn't support push notifications - try Chrome or "
          'Edge.',
        ),
      ),
      PushSubscribeOutcome.failed || PushSubscribeOutcome.subscribed =>
        const SnackBar(
          content: Text('Could not turn on alerts. Please try again.'),
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: _busy ? null : _toggle,
      tooltip: _subscribed
          ? 'Turn off threat alerts on this device'
          : 'Get alerted on this device when a threat is blocked',
      icon: _busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              _subscribed
                  ? Icons.notifications_active_outlined
                  : Icons.notifications_off_outlined,
              size: 20,
              color: _subscribed ? FortiColors.accent : null,
            ),
    );
  }
}

/// Surfaces a real backend problem - not shown for a reachable backend that
/// simply has no rows yet, since that's a legitimate state each tab already
/// renders its own empty view for.
class _BackendStatusBanner extends StatelessWidget {
  const _BackendStatusBanner();

  @override
  Widget build(BuildContext context) {
    final DashboardProvider dash = context.watch<DashboardProvider>();
    if (dash.errorMessage == null) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 34, vertical: 12),
      color: FortiColors.danger.withValues(alpha: 0.10),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.cloud_off_outlined,
            size: 16,
            color: FortiColors.danger,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              "Can't reach the cloud right now (${dash.errorMessage}).",
              style: const TextStyle(fontSize: 12.5, color: FortiColors.danger),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
