import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/backup_block_model.dart';
import '../../models/snapshot_model.dart';
import '../../providers/dashboard_provider.dart';
import '../../services/recovery_service.dart';
import '../../theme/app_theme.dart';
import '../widgets/restore_progress_dialog.dart';

/// Recovery workflow, as three plain steps:
/// pick a computer → pick a date → get your files back.
class RestoreTab extends StatefulWidget {
  const RestoreTab({super.key});

  @override
  State<RestoreTab> createState() => _RestoreTabState();
}

class _RestoreTabState extends State<RestoreTab> {
  String? _device;
  String? _snapshotId;

  /// Paths the operator ticked in the tree. Empty means "everything".
  final Set<String> _selectedPaths = <String>{};

  /// One engine for the tab so its progress stream survives between restores.
  final RecoveryService _recovery = RecoveryService();

  /// Result of the most recent restore, shown until another one runs.
  RestoreResult? _lastResult;

  @override
  void dispose() {
    _recovery.dispose();
    super.dispose();
  }

  String _resolveDevice(DashboardProvider dash) {
    final List<String> devices = dash.devices;
    if (devices.isEmpty) return '';
    if (_device != null && devices.contains(_device)) return _device!;
    return devices.first;
  }

  Snapshot? _resolveSnapshot(DashboardProvider dash, String device) {
    final List<Snapshot> list = dash.snapshotsForDevice(device);
    if (list.isEmpty) return null;
    if (_snapshotId != null) {
      for (final Snapshot s in list) {
        if (s.id == _snapshotId) return s;
      }
    }
    return list.first;
  }

  /// Confirm → collect passphrase → run the engine behind the progress modal.
  Future<void> _runRestore(Snapshot snapshot, int fileCount) async {
    final DashboardProvider dash = context.read<DashboardProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);

    final String? secretKey = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _RestoreConfirmDialog(
        snapshot: snapshot,
        fileCount: fileCount,
      ),
    );

    // Null means cancelled; the dialog will not return an empty passphrase.
    if (secretKey == null) return;
    if (!mounted) return;

    // "restoring" is a transient in-progress flag, not an outcome - it must
    // revert once this attempt finishes, whatever the outcome. If it was
    // already stuck on "restoring" from an earlier abandoned attempt, treat
    // that as success rather than perpetuating the stuck state.
    final SnapshotStatus originalStatus =
        snapshot.status == SnapshotStatus.restoring
        ? SnapshotStatus.success
        : snapshot.status;

    // Flip the snapshot to "restoring" so other viewers of the console see it.
    await dash.requestRestore(snapshot.id);
    if (!mounted) return;

    RestoreResult? result;
    try {
      result = await RestoreProgressDialog.show(
        context: context,
        service: _recovery,
        snapshot: snapshot,
        secretKey: secretKey,
        selectedPaths: Set<String>.from(_selectedPaths),
      );
    } finally {
      await dash.finishRestore(snapshot.id, originalStatus);
    }

    if (!mounted) return;

    if (result == null) {
      // The modal already explained the failure in detail; the snackbar just
      // keeps it visible after the dialog closes.
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Restore did not finish. No files were saved.'),
          backgroundColor: FortiColors.danger,
        ),
      );
      return;
    }

    setState(() => _lastResult = result);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Saved ${result.files.length} file(s) from '
          '${snapshot.deviceName} in ${result.rtoLabel}.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final DashboardProvider dash = context.watch<DashboardProvider>();
    final String device = _resolveDevice(dash);
    final Snapshot? snapshot = device.isEmpty
        ? null
        : _resolveSnapshot(dash, device);

    if (dash.devices.isEmpty) {
      return const _NothingToRestorePanel();
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(34, 28, 34, 40),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final bool twoColumn = constraints.maxWidth >= 1040;

          final Widget left = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (_lastResult != null) ...<Widget>[
                _LastRestoreBanner(result: _lastResult!),
                const SizedBox(height: 20),
              ],
              _TargetPanel(
                devices: dash.devices,
                selected: device,
                onChanged: (String? value) => setState(() {
                  _device = value;
                  _snapshotId = null;
                  _selectedPaths.clear();
                }),
              ),
              const SizedBox(height: 20),
              _SnapshotPicker(
                dash: dash,
                snapshots: device.isEmpty
                    ? const <Snapshot>[]
                    : dash.snapshotsForDevice(device),
                selectedId: snapshot?.id,
                onSelect: (Snapshot s) => setState(() {
                  _snapshotId = s.id;
                  _selectedPaths.clear();
                }),
              ),
            ],
          );

          final List<BackupBlock> allBlocks = snapshot == null
              ? const <BackupBlock>[]
              : dash.blocksForSnapshot(snapshot);
          // A quarantined block is still part of the snapshot's manifest (the
          // agent records that the file existed) but its ciphertext was never
          // uploaded, so offering to restore it would just fail - it belongs
          // in the Threats tab, not here.
          final List<BackupBlock> restorable = allBlocks
              .where((BackupBlock b) => b.isRestorable)
              .toList(growable: false);
          final int blockedCount = allBlocks.length - restorable.length;

          final Widget right = _FileTreePanel(
            snapshot: snapshot,
            blocks: restorable,
            blockedCount: blockedCount,
            selectedPaths: _selectedPaths,
            onToggle: (String path, bool selected) => setState(() {
              if (selected) {
                _selectedPaths.add(path);
              } else {
                _selectedPaths.remove(path);
              }
            }),
            onRestore: snapshot == null
                ? null
                : () => _runRestore(
                    snapshot,
                    _selectedPaths.isEmpty
                        ? snapshot.totalFiles
                        : _selectedPaths.length,
                  ),
          );

          if (!twoColumn) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[left, const SizedBox(height: 20), right],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(width: 380, child: left),
              const SizedBox(width: 22),
              Expanded(child: right),
            ],
          );
        },
      ),
    );
  }
}

/// Numbered step header used by each panel, so the flow reads as 1-2-3.
class _StepHeader extends StatelessWidget {
  const _StepHeader({
    required this.step,
    required this.label,
    required this.hint,
    this.trailing,
  });

  final String step;
  final String label;
  final String hint;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Container(
          height: 26,
          width: 26,
          decoration: BoxDecoration(
            color: FortiColors.accent.withValues(alpha: 0.14),
            shape: BoxShape.circle,
            border: Border.all(
              color: FortiColors.accent.withValues(alpha: 0.35),
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            step,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: FortiColors.accent,
            ),
          ),
        ),
        const SizedBox(width: 13),
        Expanded(
          child: LabelWithHint(
            label: label,
            hint: hint,
            labelStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: FortiColors.textPrimary,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}

/// Confirms the restore and collects the decryption passphrase.
class _RestoreConfirmDialog extends StatefulWidget {
  const _RestoreConfirmDialog({
    required this.snapshot,
    required this.fileCount,
  });

  final Snapshot snapshot;
  final int fileCount;

  @override
  State<_RestoreConfirmDialog> createState() => _RestoreConfirmDialogState();
}

class _RestoreConfirmDialogState extends State<_RestoreConfirmDialog> {
  final TextEditingController _key = TextEditingController();
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  void _submit() {
    final String value = _key.text.trim();
    if (value.isEmpty) {
      // Catch the empty case here so the operator is not sent through the
      // whole download stage before being told.
      setState(() => _error = 'Enter the passphrase used by the agent.');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      contentPadding: const EdgeInsets.fromLTRB(28, 28, 28, 12),
      content: SizedBox(
        width: 430,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const IconBadge(
                  icon: Icons.lock_open_outlined,
                  color: FortiColors.accent,
                  size: 40,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    'Unlock your files',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              'Getting back ${widget.fileCount} item(s) from '
              '${widget.snapshot.deviceName}, saved '
              '${formatTimestamp(widget.snapshot.timestamp)}.',
              style: const TextStyle(
                fontSize: 13,
                height: 1.55,
                color: FortiColors.textSecondary,
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _key,
              obscureText: _obscure,
              autofocus: true,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Your passphrase',
                errorText: _error,
                prefixIcon: const Icon(Icons.key_outlined, size: 18),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              'Files are unlocked here in your browser. The passphrase is '
              'never sent to the cloud, and cannot be recovered if lost.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.55,
                color: FortiColors.textMuted,
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Restore files')),
      ],
    );
  }
}

/// Sticky readout for the previous restore in this session.
class _LastRestoreBanner extends StatelessWidget {
  const _LastRestoreBanner({required this.result});

  final RestoreResult result;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      tint: FortiColors.success,
      padding: const EdgeInsets.all(20),
      child: Row(
        children: <Widget>[
          const IconBadge(
            icon: Icons.check_circle_outline,
            color: FortiColors.success,
            size: 40,
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'Last restore succeeded',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: FortiColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${result.files.length} file(s) in ${result.rtoLabel} · '
                  '${result.blocksFetched} pieces fetched',
                  style: const TextStyle(
                    fontSize: 12,
                    color: FortiColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TargetPanel extends StatelessWidget {
  const _TargetPanel({
    required this.devices,
    required this.selected,
    required this.onChanged,
  });

  final List<String> devices;
  final String selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const _StepHeader(
            step: '1',
            label: 'Which computer?',
            hint: 'target machine',
          ),
          const SizedBox(height: 18),
          DropdownButtonFormField<String>(
            initialValue: selected.isEmpty ? null : selected,
            isExpanded: true,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.computer_outlined, size: 18),
            ),
            dropdownColor: FortiColors.surfaceHigh,
            borderRadius: BorderRadius.circular(12),
            items: devices
                .map(
                  (String d) => DropdownMenuItem<String>(
                    value: d,
                    child: Text(d, style: const TextStyle(fontSize: 13.5)),
                  ),
                )
                .toList(),
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// Backup dates for the chosen machine, newest first.
class _SnapshotPicker extends StatelessWidget {
  const _SnapshotPicker({
    required this.dash,
    required this.snapshots,
    required this.selectedId,
    required this.onSelect,
  });

  final DashboardProvider dash;
  final List<Snapshot> snapshots;
  final String? selectedId;
  final ValueChanged<Snapshot> onSelect;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
            child: _StepHeader(
              step: '2',
              label: 'Restore from when?',
              hint: 'point-in-time restore point',
              trailing: Text(
                '${snapshots.length}',
                style: const TextStyle(
                  fontSize: 12,
                  color: FortiColors.textMuted,
                ),
              ),
            ),
          ),
          const Divider(),
          if (snapshots.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 42, horizontal: 22),
              child: Center(
                child: Text(
                  'No backups for this computer yet.',
                  style: TextStyle(
                    color: FortiColors.textMuted,
                    fontSize: 12.5,
                  ),
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 10),
                itemCount: snapshots.length,
                itemBuilder: (BuildContext context, int index) {
                  final Snapshot s = snapshots[index];
                  final bool active = s.id == selectedId;
                  final SnapshotStatus status = dash.effectiveStatus(s);

                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 3,
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => onSelect(s),
                        borderRadius: BorderRadius.circular(12),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 13,
                          ),
                          decoration: BoxDecoration(
                            color: active
                                ? FortiColors.accent.withValues(alpha: 0.10)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: active
                                  ? FortiColors.accent.withValues(alpha: 0.35)
                                  : Colors.transparent,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                active
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_unchecked,
                                size: 18,
                                color: active
                                    ? FortiColors.accent
                                    : FortiColors.textMuted,
                              ),
                              const SizedBox(width: 13),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      formatRelative(s.timestamp),
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: FortiColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      '${formatTimestamp(s.timestamp)} · '
                                      '${s.totalFiles} files',
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: FortiColors.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (status != SnapshotStatus.success)
                                StatusPill(
                                  label: status == SnapshotStatus.flagged
                                      ? 'Threat found'
                                      : 'Restoring',
                                  color: status.color,
                                  dense: true,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// File list for the selected backup plus the restore trigger.
class _FileTreePanel extends StatelessWidget {
  const _FileTreePanel({
    required this.snapshot,
    required this.blocks,
    required this.blockedCount,
    required this.selectedPaths,
    required this.onToggle,
    required this.onRestore,
  });

  final Snapshot? snapshot;
  final List<BackupBlock> blocks;

  /// Files in this snapshot that were blocked as suspicious and so aren't
  /// offered here - see them under the Threats tab instead.
  final int blockedCount;
  final Set<String> selectedPaths;
  final void Function(String path, bool selected) onToggle;
  final VoidCallback? onRestore;

  /// Groups block paths into `folder -> files`, which is enough structure for
  /// a two-level tree without a real directory index.
  Map<String, List<BackupBlock>> get _tree {
    final Map<String, List<BackupBlock>> grouped =
        <String, List<BackupBlock>>{};
    for (final BackupBlock b in blocks) {
      final String path = b.sourcePath.isEmpty ? 'Unknown' : b.sourcePath;
      final int cut = path.lastIndexOf(RegExp(r'[\\/]'));
      final String folder = cut <= 0 ? 'Root' : path.substring(0, cut);
      grouped.putIfAbsent(folder, () => <BackupBlock>[]).add(b);
    }
    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    final Map<String, List<BackupBlock>> tree = _tree;
    final int selectedCount = selectedPaths.length;

    return GlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
            child: _StepHeader(
              step: '3',
              label: 'What to bring back?',
              hint: 'files in this restore point',
              trailing: snapshot == null
                  ? null
                  : StatusPill(
                      label: selectedCount == 0
                          ? 'Everything'
                          : '$selectedCount picked',
                      color: FortiColors.accent,
                      dense: true,
                    ),
            ),
          ),
          const Divider(),
          if (blockedCount > 0)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
              color: FortiColors.warning.withValues(alpha: 0.08),
              child: Row(
                children: <Widget>[
                  const Icon(
                    Icons.gpp_bad_outlined,
                    size: 15,
                    color: FortiColors.warning,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '$blockedCount file${blockedCount == 1 ? '' : 's'} in this '
                      'backup ${blockedCount == 1 ? 'was' : 'were'} blocked as '
                      'suspicious, so ${blockedCount == 1 ? "it isn't" : "they aren't"} '
                      'available here — see the Threats tab.',
                      style: const TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: FortiColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (snapshot == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 64, horizontal: 24),
              child: Center(
                child: Text(
                  'Choose a computer and a date to see its files.',
                  style: TextStyle(
                    color: FortiColors.textMuted,
                    fontSize: 12.5,
                  ),
                ),
              ),
            )
          else if (tree.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 64, horizontal: 24),
              child: Center(
                child: Text(
                  'File list for this backup is not cached locally. '
                  'Restoring everything still works.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: FortiColors.textMuted,
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: tree.entries.map((
                  MapEntry<String, List<BackupBlock>> entry,
                ) {
                  return Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      initiallyExpanded: true,
                      tilePadding: const EdgeInsets.symmetric(horizontal: 22),
                      childrenPadding: const EdgeInsets.only(left: 18),
                      leading: const Icon(Icons.folder_outlined, size: 18),
                      title: Text(
                        entry.key,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontFamily: 'Consolas',
                          color: FortiColors.textSecondary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${entry.value.length} item(s)',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: FortiColors.textMuted,
                        ),
                      ),
                      children: entry.value.map((BackupBlock b) {
                        final String path = b.sourcePath.isEmpty
                            ? b.fileHash
                            : b.sourcePath;
                        final bool checked = selectedPaths.contains(path);

                        return CheckboxListTile(
                          value: checked,
                          onChanged: (bool? v) => onToggle(path, v ?? false),
                          controlAffinity: ListTileControlAffinity.leading,
                          dense: true,
                          activeColor: FortiColors.accent,
                          checkColor: const Color(0xFF00201C),
                          title: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  _fileName(path),
                                  style: const TextStyle(fontSize: 13),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                b.readableSize,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: FortiColors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  );
                }).toList(),
              ),
            ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: onRestore,
                  icon: const Icon(Icons.restore, size: 20),
                  label: Text(
                    selectedCount == 0
                        ? 'Restore everything'
                        : 'Restore $selectedCount item(s)',
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Files download to this computer. Nothing on the original '
                  'machine is changed.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    color: FortiColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _fileName(String path) {
    final List<String> parts = path.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? path : parts.last;
  }
}

/// Shown when no machine has ever backed up, so there is nothing to restore.
class _NothingToRestorePanel extends StatelessWidget {
  const _NothingToRestorePanel();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(34),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: GlassCard(
            padding: const EdgeInsets.all(38),
            child: Column(
              children: <Widget>[
                const IconBadge(
                  icon: Icons.history_toggle_off_outlined,
                  color: FortiColors.textSecondary,
                  size: 54,
                ),
                const SizedBox(height: 22),
                Text(
                  'Nothing to restore yet',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Once the desktop agent completes its first backup, your '
                  'restore points will appear here.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: FortiColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
