import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../controllers/agent_controller.dart';
import '../../models/backup_block_model.dart';
import '../../providers/auth_provider.dart';
import '../../providers/dashboard_provider.dart';
import '../../services/agent_log.dart';
import '../../services/agent_scheduler_service.dart'
    show AgentState, BackupRunResult;
import '../../theme/app_theme.dart';

/// Compact tray popover for the Windows desktop agent.
///
/// Thin view over [AgentController]: every number and state shown here comes
/// from the real scheduler/block-splitter pipeline, not a local simulation -
/// the passphrase and folder entered here are the ones actually used to
/// encrypt and watch real files.
class AgentTrayView extends StatefulWidget {
  const AgentTrayView({super.key});

  @override
  State<AgentTrayView> createState() => _AgentTrayViewState();
}

class _AgentTrayViewState extends State<AgentTrayView> with WindowListener {
  static const String _notifyScope = 'Notifications';

  late final AgentController _controller;
  StreamSubscription<Map<String, dynamic>>? _alertSub;
  bool _showActivity = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _controller = AgentController()..addListener(_onControllerChanged);
    unawaited(_controller.initialize());

    // Native toast the moment any device raises a quarantine alert - the
    // fleet-wide equivalent of push while this tray agent is running, since
    // true OS push (Windows WNS) needs a separate Microsoft service this
    // app deliberately doesn't depend on.
    unawaited(_setUpNotifications());
    _alertSub = context.read<DashboardProvider>().newQuarantineAlerts.listen(
      _onNewAlert,
    );
  }

  /// A release-mode `.exe` has no attached console, so a silently swallowed
  /// exception here is completely invisible to the operator - it must land
  /// in the activity log (rendered in this view) or it may as well not have
  /// happened at all.
  Future<void> _setUpNotifications() async {
    try {
      await localNotifier.setup(
        appName: 'FortiBackup Agent',
        shortcutPolicy: ShortcutPolicy.requireCreate,
      );
      AgentLog.instance.info(_notifyScope, 'Desktop notifications ready');
    } catch (e) {
      AgentLog.instance.error(
        _notifyScope,
        'Could not set up desktop notifications: $e',
      );
    }
  }

  @override
  void dispose() {
    _alertSub?.cancel();
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    windowManager.removeListener(this);
    super.dispose();
  }

  void _onNewAlert(Map<String, dynamic> row) {
    final String device = (row['device_name'] as String?) ?? 'Unknown device';
    final String path = (row['source_path'] as String?) ?? '';
    try {
      LocalNotification(
        title: 'Ransomware signature detected',
        body: 'Blocked on $device${path.isEmpty ? '' : ' - $path'}',
      ).show();
    } catch (e) {
      AgentLog.instance.error(_notifyScope, 'Could not show toast: $e');
    }
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  /// Hide to tray instead of quitting when the operator closes the window.
  @override
  void onWindowClose() async {
    final bool prevented = await windowManager.isPreventClose();
    if (prevented) await windowManager.hide();
  }

  Future<void> _pickWatchFolder() async {
    final String? result = await getDirectoryPath(
      initialDirectory: _controller.targetDirectory,
      confirmButtonText: 'Watch this folder',
    );
    if (result != null && result.isNotEmpty) {
      await _controller.setTargetDirectory(result);
    }
  }

  /// Common cadences; picking one calls [AgentController.setInterval].
  static const List<Duration> _intervalChoices = <Duration>[
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(hours: 1),
    Duration(hours: 2),
    Duration(hours: 4),
    Duration(hours: 6),
    Duration(hours: 12),
    Duration(hours: 24),
  ];

  Future<void> _editInterval() async {
    final Duration? result = await showDialog<Duration>(
      context: context,
      builder: (BuildContext context) => SimpleDialog(
        title: const Text('Backup frequency'),
        children: _intervalChoices
            .map((Duration d) {
              final bool selected = d == _controller.interval;
              return SimpleDialogOption(
                onPressed: () => Navigator.of(context).pop(d),
                child: Row(
                  children: <Widget>[
                    Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 17,
                      color: selected
                          ? FortiColors.accent
                          : FortiColors.textMuted,
                    ),
                    const SizedBox(width: 12),
                    Text('Every ${_formatInterval(d)}'),
                  ],
                ),
              );
            })
            .toList(growable: false),
      ),
    );

    if (result != null) _controller.setInterval(result);
  }

  /// Deletes a quarantined file from disk, after an explicit confirmation.
  ///
  /// Irreversible and outside the app's own data, so it names the file and
  /// says plainly that it is not a recycle-bin move. The Supabase quarantine
  /// record is untouched, so the console still shows the incident afterwards.
  Future<void> _confirmDeleteQuarantined(String path) async {
    final String name = path.split(RegExp(r'[\\/]')).last;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Delete this file?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SelectableText(
              name,
              style: const TextStyle(
                fontFamily: 'Consolas',
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              path,
              style: const TextStyle(
                fontSize: 11,
                color: FortiColors.textMuted,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'This permanently removes the file from your computer. It is '
              'not moved to the Recycle Bin, and it was never uploaded, so '
              'there is no backup copy to restore it from.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.5,
                color: FortiColors.textSecondary,
              ),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: FortiColors.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete permanently'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    final bool ok = await _controller.deleteQuarantinedFile(path);
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok ? 'Deleted $name' : (_controller.errorMessage ?? 'Delete failed'),
        ),
        backgroundColor: ok ? null : FortiColors.danger,
      ),
    );
  }

  Future<void> _editPassphrase() async {
    final TextEditingController ctrl = TextEditingController();
    bool obscure = true;
    bool busy = false;
    String? dialogError;

    // Returns true only once the passphrase has been validated and installed.
    // Validation happens inside the dialog rather than after it closes, so the
    // Save button can show progress and a rejected passphrase can be corrected
    // in place instead of reopening the dialog from scratch.
    final bool? saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) => StatefulBuilder(
        builder: (BuildContext context, StateSetter setDialogState) {
          Future<void> submit() async {
            if (busy) return;
            setDialogState(() {
              busy = true;
              dialogError = null;
            });
            final bool ok = await _controller.setSecretKey(ctrl.text);
            if (!context.mounted) return;
            if (ok) {
              Navigator.of(context).pop(true);
              return;
            }
            setDialogState(() {
              busy = false;
              dialogError =
                  _controller.errorMessage ?? 'Could not save passphrase.';
            });
          }

          return AlertDialog(
            title: const Text('Encryption passphrase'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  obscureText: obscure,
                  enabled: !busy,
                  onSubmitted: (_) => submit(),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.key_outlined, size: 18),
                    suffixIcon: IconButton(
                      icon: Icon(
                        obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                      onPressed: busy
                          ? null
                          : () => setDialogState(() => obscure = !obscure),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                if (busy)
                  const Text(
                    'Deriving your AES-256 key… this takes a moment.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: FortiColors.textSecondary,
                    ),
                  )
                else if (dialogError != null)
                  Text(
                    dialogError!,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: FortiColors.danger,
                    ),
                  )
                else
                  const Text(
                    'Used to derive the AES-256 key. Never sent anywhere, and '
                    'not recoverable if lost - the same passphrase is needed '
                    'later to restore.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: FortiColors.textMuted,
                    ),
                  ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                onPressed: busy ? null : () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: busy ? null : submit,
                child: busy
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: FortiColors.canvas,
                        ),
                      )
                    : const Text('Save'),
              ),
            ],
          );
        },
      ),
    );

    if (!mounted || saved != true) return;

    if (_controller.isPaused) _controller.resumeScheduler();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Passphrase saved. Agent armed.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final DashboardProvider dash = context.watch<DashboardProvider>();
    final AgentController controller = _controller;
    final bool running = controller.isRunning;

    return Scaffold(
      body: Column(
        children: <Widget>[
          _TitleBar(controller: controller),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (controller.hasAlert) ...<Widget>[
                    _AlertBanner(
                      controller: controller,
                      onDelete: _confirmDeleteQuarantined,
                    ),
                    const SizedBox(height: 16),
                  ],
                  _StatusHero(controller: controller),
                  const SizedBox(height: 16),
                  _WatchFolderTile(
                    path:
                        controller.targetDirectory ??
                        'Resolving default folder…',
                    onChange: running ? null : _pickWatchFolder,
                  ),
                  const SizedBox(height: 12),
                  _PassphraseTile(
                    hasSecretKey: controller.hasSecretKey,
                    onChange: running ? null : _editPassphrase,
                  ),
                  const SizedBox(height: 12),
                  _CountdownTile(
                    remaining: controller.untilNextRun,
                    lastRun: controller.lastRun,
                    running: running,
                    isPaused: controller.isPaused,
                    interval: controller.interval,
                    onTogglePaused: controller.hasSecretKey
                        ? controller.togglePaused
                        : null,
                    onEditInterval: running ? null : _editInterval,
                  ),
                  const SizedBox(height: 12),
                  _AgentStats(dash: dash),
                  if (controller.lastResult != null) ...<Widget>[
                    const SizedBox(height: 12),
                    _ChangesTile(result: controller.lastResult!),
                  ],
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: (running || !controller.hasSecretKey)
                        ? null
                        : () => controller.startBackupNow(),
                    icon: Icon(
                      running ? Icons.hourglass_top : Icons.backup_outlined,
                      size: 19,
                    ),
                    label: Text(running ? 'Backup running…' : 'Backup Now'),
                  ),
                  if (!controller.hasSecretKey) ...<Widget>[
                    const SizedBox(height: 8),
                    const Text(
                      'Set a passphrase above to enable backups.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: FortiColors.textMuted,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                  const SizedBox(height: 14),
                  _ActivityDisclosure(
                    expanded: _showActivity,
                    entries: controller.logTail,
                    onToggle: () =>
                        setState(() => _showActivity = !_showActivity),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => windowManager.hide(),
                          icon: const Icon(Icons.keyboard_arrow_down, size: 17),
                          label: const Text('Hide to tray'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: context.read<AuthProvider>().signOut,
                          icon: const Icon(Icons.logout, size: 16),
                          label: const Text('Sign out'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Maps the engine's real [AgentState] to a status dot color.
Color _colorFor(AgentState state) => switch (state) {
  AgentState.idle => FortiColors.success,
  AgentState.scanning => FortiColors.info,
  AgentState.encrypting => FortiColors.warning,
  AgentState.uploading => FortiColors.accent,
  AgentState.alert => FortiColors.danger,
};

IconData _iconFor(AgentState state) => switch (state) {
  AgentState.idle => Icons.shield_outlined,
  AgentState.scanning => Icons.radar,
  AgentState.encrypting => Icons.lock_outline,
  AgentState.uploading => Icons.cloud_upload_outlined,
  AgentState.alert => Icons.gpp_maybe_outlined,
};

/// "15m", "1h", "12h" - compact cadence label for the countdown tile.
String _formatInterval(Duration d) {
  if (d.inHours > 0 && d.inMinutes % 60 == 0) return '${d.inHours}h';
  return '${d.inMinutes}m';
}

/// Draggable custom title bar (the native one is hidden).
class _TitleBar extends StatelessWidget {
  const _TitleBar({required this.controller});

  final AgentController controller;

  @override
  Widget build(BuildContext context) {
    return DragToMoveArea(
      child: Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: FortiColors.border)),
        ),
        child: Row(
          children: <Widget>[
            const Icon(
              Icons.shield_moon_outlined,
              size: 18,
              color: FortiColors.accent,
            ),
            const SizedBox(width: 9),
            const Text(
              'FortiBackup Agent',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: FortiColors.textPrimary,
              ),
            ),
            const Spacer(),
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: _colorFor(controller.state),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
            IconButton(
              onPressed: () => windowManager.minimize(),
              tooltip: 'Minimize',
              iconSize: 16,
              constraints: const BoxConstraints.tightFor(width: 30, height: 30),
              icon: const Icon(Icons.remove),
            ),
            IconButton(
              onPressed: () => windowManager.close(),
              tooltip: 'Close to tray',
              iconSize: 16,
              constraints: const BoxConstraints.tightFor(width: 30, height: 30),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }
}

/// Red banner shown while a run is halted on a suspected ransomware block.
/// Quarantine banner: what was caught, and what to do about it.
///
/// Lists every isolated file by its real on-disk name, because the operator's
/// next action happens in Explorer and a truncated absolute path is useless
/// for that. The full path is still shown, smaller, so the file can actually
/// be found.
class _AlertBanner extends StatelessWidget {
  const _AlertBanner({required this.controller, required this.onDelete});

  final AgentController controller;
  final Future<void> Function(String path) onDelete;

  static String _fileName(String path) {
    final List<String> parts = path.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? path : parts.last;
  }

  static String _folder(String path) {
    final int cut = path.lastIndexOf(RegExp(r'[\\/]'));
    return cut <= 0 ? path : path.substring(0, cut);
  }

  @override
  Widget build(BuildContext context) {
    final List<String> paths = controller.quarantinedPaths;
    final int n = paths.length;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: FortiColors.danger.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: FortiColors.danger.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(
                Icons.gpp_maybe_outlined,
                size: 18,
                color: FortiColors.danger,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  n <= 1
                      ? 'Suspicious file quarantined'
                      : '$n suspicious files quarantined',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: FortiColors.danger,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Kept out of the cloud so it cannot overwrite good backups. '
            'Everything else in the folder was backed up normally.',
            style: TextStyle(
              fontSize: 11,
              height: 1.45,
              color: FortiColors.textSecondary,
            ),
          ),
          for (final String path in paths) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: FortiColors.canvas.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        // The name, in full and never ellipsised - this is
                        // what the operator looks for on disk.
                        SelectableText(
                          _fileName(path),
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            fontFamily: 'Consolas',
                            color: FortiColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _folder(path),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: FortiColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Tooltip(
                    message: 'Delete this file from your computer',
                    child: IconButton(
                      icon: const Icon(Icons.delete_outline, size: 18),
                      color: FortiColors.danger,
                      onPressed: () => onDelete(path),
                    ),
                  ),
                  Tooltip(
                    message: 'Leave the file alone and stop warning me',
                    child: IconButton(
                      icon: const Icon(
                        Icons.notifications_off_outlined,
                        size: 17,
                      ),
                      color: FortiColors.textMuted,
                      onPressed: () => controller.dismissQuarantined(path),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton(
              onPressed: controller.acknowledgeAlert,
              child: Text(n > 1 ? 'Dismiss all' : 'Acknowledge'),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusHero extends StatelessWidget {
  const _StatusHero({required this.controller});

  final AgentController controller;

  @override
  Widget build(BuildContext context) {
    final AgentState state = controller.state;
    final bool running = state.isRunning;
    final Color color = _colorFor(state);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: color.withValues(alpha: 0.4)),
                  ),
                  child: Icon(_iconFor(state), size: 20, color: color),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const SectionLabel('Agent status'),
                      const SizedBox(height: 4),
                      Text(
                        state.label,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          color: color,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (running) ...<Widget>[
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: controller.progress.fraction,
                  minHeight: 6,
                  color: color,
                  backgroundColor: FortiColors.surfaceElevated,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '${controller.progress.filesDone}/${controller.progress.filesTotal} '
                'files · ${(controller.progress.fraction * 100).round()}%',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: FortiColors.textMuted,
                ),
              ),
            ] else ...<Widget>[
              const SizedBox(height: 12),
              Text(
                controller.statusLine,
                style: const TextStyle(
                  fontSize: 12,
                  color: FortiColors.textSecondary,
                  height: 1.4,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _WatchFolderTile extends StatelessWidget {
  const _WatchFolderTile({required this.path, required this.onChange});

  final String path;
  final VoidCallback? onChange;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          children: <Widget>[
            const Icon(
              Icons.folder_open_outlined,
              size: 18,
              color: FortiColors.textSecondary,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const SectionLabel('Watch folder'),
                  const SizedBox(height: 5),
                  Text(
                    path,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontFamily: 'Consolas',
                      color: FortiColors.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onChange,
              tooltip: 'Change folder',
              iconSize: 17,
              icon: const Icon(Icons.edit_outlined),
            ),
          ],
        ),
      ),
    );
  }
}

class _PassphraseTile extends StatelessWidget {
  const _PassphraseTile({required this.hasSecretKey, required this.onChange});

  final bool hasSecretKey;
  final VoidCallback? onChange;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          children: <Widget>[
            Icon(
              hasSecretKey ? Icons.lock_outlined : Icons.lock_open_outlined,
              size: 18,
              color: hasSecretKey
                  ? FortiColors.textSecondary
                  : FortiColors.warning,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const SectionLabel('Encryption passphrase'),
                  const SizedBox(height: 5),
                  Text(
                    hasSecretKey ? 'Configured' : 'Not set',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: hasSecretKey
                          ? FortiColors.textPrimary
                          : FortiColors.warning,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onChange,
              tooltip: hasSecretKey ? 'Change passphrase' : 'Set passphrase',
              iconSize: 17,
              icon: const Icon(Icons.edit_outlined),
            ),
          ],
        ),
      ),
    );
  }
}

class _CountdownTile extends StatelessWidget {
  const _CountdownTile({
    required this.remaining,
    required this.lastRun,
    required this.running,
    required this.isPaused,
    required this.interval,
    required this.onTogglePaused,
    required this.onEditInterval,
  });

  final Duration? remaining;
  final DateTime? lastRun;
  final bool running;
  final bool isPaused;
  final Duration interval;
  final VoidCallback? onTogglePaused;
  final VoidCallback? onEditInterval;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: <Widget>[
            const Icon(
              Icons.timer_outlined,
              size: 18,
              color: FortiColors.textSecondary,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      const SectionLabel('Next scheduled backup'),
                      const Spacer(),
                      Text(
                        'every ${_formatInterval(interval)}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: FortiColors.textMuted,
                        ),
                      ),
                      InkWell(
                        onTap: onEditInterval,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: Icon(
                            Icons.edit_outlined,
                            size: 13,
                            color: onEditInterval == null
                                ? FortiColors.textMuted.withValues(alpha: 0.4)
                                : FortiColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    running
                        ? 'Running now'
                        : (isPaused || remaining == null
                              ? 'Paused'
                              : formatDuration(remaining!)),
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                      color: FortiColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Text(
                  lastRun == null ? 'never' : formatRelative(lastRun!),
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: FortiColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: onTogglePaused,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 0),
                  ),
                  child: Text(
                    isPaused ? 'Resume' : 'Pause',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// What changed in the watch folder on the last completed run.
///
/// Backups are additive, so a deleted file produces no event of its own - it
/// simply stops appearing in new snapshots. That is correct (older restore
/// points must keep it) but invisible, and an operator who deletes something
/// and then runs a backup reasonably expects the agent to acknowledge it.
/// This is that acknowledgement.
class _ChangesTile extends StatelessWidget {
  const _ChangesTile({required this.result});

  final BackupRunResult result;

  @override
  Widget build(BuildContext context) {
    final bool quiet = !result.hasChanges;

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: <Widget>[
            Icon(
              quiet ? Icons.check_circle_outline : Icons.difference_outlined,
              size: 18,
              color: quiet ? FortiColors.success : FortiColors.accent,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    'SINCE LAST BACKUP',
                    style: TextStyle(
                      fontSize: 9.5,
                      letterSpacing: 1.1,
                      fontWeight: FontWeight.w600,
                      color: FortiColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (quiet)
                    const Text(
                      'No changes detected',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: FortiColors.textSecondary,
                      ),
                    )
                  else
                    Wrap(
                      spacing: 14,
                      runSpacing: 2,
                      children: <Widget>[
                        if (result.addedPaths.isNotEmpty)
                          _ChangeCount(
                            count: result.addedPaths.length,
                            label: 'added',
                            color: FortiColors.success,
                          ),
                        if (result.modifiedPaths.isNotEmpty)
                          _ChangeCount(
                            count: result.modifiedPaths.length,
                            label: 'changed',
                            color: FortiColors.info,
                          ),
                        if (result.removedPaths.isNotEmpty)
                          _ChangeCount(
                            count: result.removedPaths.length,
                            label: 'removed',
                            color: FortiColors.warning,
                          ),
                      ],
                    ),
                ],
              ),
            ),
            if (!quiet)
              Tooltip(
                // The paths themselves matter more than the counts when
                // something unexpected moved, but there is no room for them
                // in a tray-sized window.
                message: <String>[
                  ...result.addedPaths.map((String p) => '+ $p'),
                  ...result.modifiedPaths.map((String p) => '~ $p'),
                  ...result.removedPaths.map((String p) => '- $p'),
                ].take(20).join('\n'),
                child: const Icon(
                  Icons.info_outline,
                  size: 15,
                  color: FortiColors.textMuted,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ChangeCount extends StatelessWidget {
  const _ChangeCount({
    required this.count,
    required this.label,
    required this.color,
  });

  final int count;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          '$count',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            color: FortiColors.textSecondary,
          ),
        ),
      ],
    );
  }
}

class _AgentStats extends StatelessWidget {
  const _AgentStats({required this.dash});

  final DashboardProvider dash;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: <Widget>[
            _Stat(
              label: 'Deduped',
              value: '${dash.dedupSavingsPercent.toStringAsFixed(0)}%',
              color: FortiColors.accent,
            ),
            _Stat(
              label: 'Stored',
              value: formatBytes(dash.totalBackedUpBytes),
              color: FortiColors.textPrimary,
            ),
            _Stat(
              label: 'Alerts',
              value: '${dash.activeAlertsCount}',
              color: dash.activeAlertsCount == 0
                  ? FortiColors.success
                  : FortiColors.danger,
            ),
          ],
        ),
      ),
    );
  }
}

/// Collapsible activity log.
///
/// A release-mode `.exe` has no attached console - this is the *only* place
/// an operator can see why something silently didn't work (notification
/// setup failing, a Supabase write erroring, and so on). Collapsed by
/// default so it stays out of the way day to day.
class _ActivityDisclosure extends StatelessWidget {
  const _ActivityDisclosure({
    required this.expanded,
    required this.entries,
    required this.onToggle,
  });

  final bool expanded;
  final List<AgentLogEntry> entries;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        InkWell(
          onTap: onToggle,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: <Widget>[
                Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: FortiColors.textMuted,
                ),
                const SizedBox(width: 4),
                const Text(
                  'Activity log',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: FortiColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          Container(
            margin: const EdgeInsets.only(top: 4),
            constraints: const BoxConstraints(maxHeight: 160),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: FortiColors.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: FortiColors.border),
            ),
            child: entries.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: Text(
                      'Nothing logged yet.',
                      style: TextStyle(
                        fontSize: 11,
                        color: FortiColors.textMuted,
                      ),
                    ),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: entries.length,
                    itemBuilder: (BuildContext context, int i) {
                      final AgentLogEntry e = entries[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          '${e.clockTime}  ${e.scope}: ${e.message}',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontFamily: 'Consolas',
                            color: switch (e.level) {
                              LogLevel.error => FortiColors.danger,
                              LogLevel.warn => FortiColors.warning,
                              LogLevel.info => FortiColors.textSecondary,
                              LogLevel.debug => FortiColors.textMuted,
                            },
                          ),
                        ),
                      );
                    },
                  ),
          ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: <Widget>[
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          const SizedBox(height: 4),
          SectionLabel(label),
        ],
      ),
    );
  }
}
