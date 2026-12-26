import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/backup_block_model.dart';
import '../../models/snapshot_model.dart';
import '../../providers/dashboard_provider.dart';
import '../../theme/app_theme.dart';

/// Fleet health at a glance: storage saved, how fresh the last backup is,
/// threats blocked, and a live table of recent backup runs.
class OverviewTab extends StatelessWidget {
  const OverviewTab({super.key});

  @override
  Widget build(BuildContext context) {
    final DashboardProvider dash = context.watch<DashboardProvider>();

    if (dash.isLoading && dash.snapshots.isEmpty && dash.blocks.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    // Nothing has ever checked in. A wall of zeroes teaches the operator
    // nothing, so show them what to do instead.
    if (dash.snapshots.isEmpty && dash.blocks.isEmpty) {
      return const _FirstRunPanel();
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(34, 28, 34, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double available = constraints.maxWidth;
              final int columns = available >= 1120
                  ? 3
                  : available >= 720
                  ? 2
                  : 1;
              const double gap = 20;
              final double cardWidth =
                  (available - gap * (columns - 1)) / columns;

              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: <Widget>[
                  SizedBox(
                    width: cardWidth,
                    child: _SavingsCard(dash: dash),
                  ),
                  SizedBox(
                    width: cardWidth,
                    child: _FreshnessCard(dash: dash),
                  ),
                  SizedBox(
                    width: cardWidth,
                    child: _ThreatsCard(dash: dash),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 20),
          _StatStrip(dash: dash),
          const SizedBox(height: 20),
          _RecentActivityTable(dash: dash),
        ],
      ),
    );
  }
}

/// Shared chrome for the three headline cards.
class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.label,
    required this.hint,
    required this.value,
    required this.icon,
    required this.accent,
    required this.child,
    this.trailing,
  });

  final String label;
  final String hint;
  final String value;
  final IconData icon;
  final Color accent;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              IconBadge(icon: icon, color: accent),
              const SizedBox(width: 14),
              Expanded(
                child: LabelWithHint(
                  label: label,
                  hint: hint,
                  labelStyle: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: FortiColors.textSecondary,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 22),
          Text(value, style: Theme.of(context).textTheme.displaySmall),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }
}

class _SavingsCard extends StatelessWidget {
  const _SavingsCard({required this.dash});

  final DashboardProvider dash;

  @override
  Widget build(BuildContext context) {
    return _MetricCard(
      label: 'Storage saved',
      hint: 'block-level deduplication',
      value: formatBytes(dash.dedupSavedBytes),
      icon: Icons.compress,
      accent: FortiColors.accent,
      trailing: StatusPill(
        label: '${dash.dedupSavingsPercent.toStringAsFixed(1)}%',
        color: FortiColors.accent,
        dense: true,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          MeterBar(
            fraction: dash.dedupSavingsFraction,
            color: FortiColors.accent,
          ),
          const SizedBox(height: 14),
          Text(
            'Only ${formatBytes(dash.totalBackedUpBytes)} of '
            '${formatBytes(dash.logicalBytes)} actually uploaded · '
            '${dash.uniqueBlockCount} unique pieces',
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: FortiColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _FreshnessCard extends StatelessWidget {
  const _FreshnessCard({required this.dash});

  final DashboardProvider dash;

  @override
  Widget build(BuildContext context) {
    final Duration? since = dash.timeSinceLastBackup;
    final bool healthy = dash.isWithinRpo;
    final Color accent = healthy ? FortiColors.success : FortiColors.warning;
    final Snapshot? latest = dash.latestSnapshot;

    return _MetricCard(
      label: 'Last backup',
      hint:
          'recovery point objective · ${DashboardProvider.rpoTarget.inHours}h target',
      value: since == null ? 'Never' : formatRelative(latest!.timestamp),
      icon: healthy ? Icons.verified_outlined : Icons.warning_amber_outlined,
      accent: accent,
      trailing: StatusPill(
        label: healthy ? 'On track' : 'Overdue',
        color: accent,
        dense: true,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          MeterBar(fraction: dash.rpoConsumedFraction, color: accent),
          const SizedBox(height: 14),
          Text(
            latest == null
                ? 'No machine has backed up yet.'
                : 'From ${latest.deviceName} · '
                      '${formatTimestamp(latest.timestamp)}',
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: FortiColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _ThreatsCard extends StatelessWidget {
  const _ThreatsCard({required this.dash});

  final DashboardProvider dash;

  @override
  Widget build(BuildContext context) {
    final int count = dash.activeAlertsCount;
    final Color accent = count == 0 ? FortiColors.success : FortiColors.danger;

    return _MetricCard(
      label: 'Threats blocked',
      hint: 'ransomware / high-entropy quarantine',
      value: '$count',
      icon: count == 0 ? Icons.shield_outlined : Icons.gpp_bad_outlined,
      accent: accent,
      trailing: StatusPill(
        label: count == 0 ? 'All clear' : 'Needs review',
        color: accent,
        dense: true,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            count == 0
                ? 'Nothing suspicious has been held back from the cloud.'
                : '${dash.quarantinedBlocks.length} file piece(s) held back · '
                      '${formatBytes(dash.quarantinedBytes)} never uploaded',
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: FortiColors.textSecondary,
            ),
          ),
          if (dash.quarantinedBlocks.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: dash.quarantinedBlocks
                  .take(3)
                  .map(
                    (BackupBlock b) => StatusPill(
                      label: b.deviceName.isEmpty ? 'Unknown' : b.deviceName,
                      color: FortiColors.forEntropy(b.entropyScore),
                      dense: true,
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }
}

/// Secondary counters that do not warrant a full card.
class _StatStrip extends StatelessWidget {
  const _StatStrip({required this.dash});

  final DashboardProvider dash;

  @override
  Widget build(BuildContext context) {
    final List<(String, String, IconData)> stats = <(String, String, IconData)>[
      (
        'Files protected',
        '${dash.totalFilesProtected}',
        Icons.description_outlined,
      ),
      (
        'Restore points',
        '${dash.snapshots.length}',
        Icons.history_toggle_off_outlined,
      ),
      ('Computers', '${dash.devices.length}', Icons.devices_outlined),
      (
        'Cloud storage used',
        formatBytes(dash.totalBackedUpBytes),
        Icons.cloud_done_outlined,
      ),
    ];

    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Wrap(
        children: stats
            .map(
              ((String, String, IconData) s) => Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 16,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(s.$3, size: 18, color: FortiColors.textMuted),
                    const SizedBox(width: 12),
                    Text(
                      s.$2,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: FortiColors.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Text(
                      s.$1,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: FortiColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            )
            .toList(),
      ),
    );
  }
}

/// Live table of recent snapshot activity, driven by the Supabase stream.
class _RecentActivityTable extends StatelessWidget {
  const _RecentActivityTable({required this.dash});

  final DashboardProvider dash;

  @override
  Widget build(BuildContext context) {
    final List<Snapshot> rows = dash.recentSnapshots(limit: 8);

    return GlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 18, 18),
            child: Row(
              children: <Widget>[
                const Icon(
                  Icons.timeline_outlined,
                  size: 19,
                  color: FortiColors.textSecondary,
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: LabelWithHint(
                    label: 'Recent backups',
                    hint: 'snapshot activity',
                    labelStyle: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: FortiColors.textPrimary,
                    ),
                  ),
                ),
                Text(
                  '${rows.length} of ${dash.snapshots.length}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: FortiColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const Divider(),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.all(44),
              child: Center(
                child: Text(
                  'No backups recorded yet.',
                  style: TextStyle(color: FortiColors.textMuted),
                ),
              ),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 900),
                child: DataTable(
                  headingRowHeight: 46,
                  dataRowMinHeight: 60,
                  dataRowMaxHeight: 60,
                  columns: const <DataColumn>[
                    DataColumn(label: Text('COMPUTER')),
                    DataColumn(label: Text('WHEN')),
                    DataColumn(label: Text('FILES'), numeric: true),
                    DataColumn(label: Text('PIECES'), numeric: true),
                    DataColumn(label: Text('SAVED')),
                    DataColumn(label: Text('RESULT')),
                  ],
                  rows: rows
                      .map((Snapshot s) => _row(context, dash, s))
                      .toList(),
                ),
              ),
            ),
        ],
      ),
    );
  }

  DataRow _row(BuildContext context, DashboardProvider dash, Snapshot s) {
    // Bytes actually uploaded vs. the file sizes this run covered - this is
    // what "saved by dedup" means for a single run: blocks that matched
    // something already in storage, whether that match came from earlier in
    // this same run or from a previous backup entirely. Comparing unique-vs-
    // total block *counts* instead would only catch the rare case of a
    // duplicate appearing twice within one run, showing 0% on almost every
    // normal backup even when cross-run dedup is working fine.
    final int logical = s.logicalBytes;
    final num dedupPct = logical <= 0
        ? 0
        : (((logical - s.bytesUploaded) / logical) * 100).clamp(0, 100);
    final SnapshotStatus status = dash.effectiveStatus(s);

    return DataRow(
      cells: <DataCell>[
        DataCell(
          Row(
            children: <Widget>[
              const Icon(
                Icons.computer_outlined,
                size: 16,
                color: FortiColors.textMuted,
              ),
              const SizedBox(width: 10),
              Text(
                s.deviceName,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
        DataCell(
          Tooltip(
            message: '${formatTimestamp(s.timestamp)}\nID: ${s.id}',
            child: Text(formatRelative(s.timestamp)),
          ),
        ),
        DataCell(Text('${s.totalFiles}')),
        DataCell(
          Tooltip(
            message: '${s.uniqueBlocks} unique of ${s.totalBlocks} total',
            child: Text('${s.uniqueBlocks}/${s.totalBlocks}'),
          ),
        ),
        DataCell(
          Text(
            '${dedupPct.toStringAsFixed(0)}%',
            style: const TextStyle(
              color: FortiColors.accent,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        DataCell(
          StatusPill(
            label: _friendlyStatus(status),
            color: status.color,
            icon: status.icon,
            dense: true,
          ),
        ),
      ],
    );
  }

  static String _friendlyStatus(SnapshotStatus status) => switch (status) {
    SnapshotStatus.success => 'Protected',
    SnapshotStatus.flagged => 'Threat found',
    SnapshotStatus.restoring => 'Restoring',
  };
}

/// Shown until the first machine checks in - explains the two steps needed
/// rather than presenting an uninformative wall of zeroes.
class _FirstRunPanel extends StatelessWidget {
  const _FirstRunPanel();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(34),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: GlassCard(
            padding: const EdgeInsets.all(38),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const IconBadge(
                      icon: Icons.cloud_upload_outlined,
                      color: FortiColors.accent,
                      size: 52,
                      gradient: true,
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Text(
                        'No backups yet',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                const Text(
                  'This console shows what the desktop agent has protected. '
                  'Nothing has been backed up so far.',
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.6,
                    color: FortiColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 28),
                const _Step(
                  number: '1',
                  title: 'Open the FortiBackup desktop agent',
                  body:
                      'Sign in with this same account so both see the '
                      'same protected files.',
                ),
                const SizedBox(height: 18),
                const _Step(
                  number: '2',
                  title: 'Pick a folder and set a passphrase',
                  body:
                      'Then press Backup Now. Your files are encrypted on '
                      'your computer before they leave it.',
                ),
                const SizedBox(height: 26),
                Container(
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: FortiColors.info.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: FortiColors.info.withValues(alpha: 0.25),
                    ),
                  ),
                  child: const Row(
                    children: <Widget>[
                      Icon(
                        Icons.info_outline,
                        size: 17,
                        color: FortiColors.info,
                      ),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Keep your passphrase safe. It is never sent to the '
                          'cloud, and files cannot be recovered without it.',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.5,
                            color: FortiColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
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

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.title, required this.body});

  final String number;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          height: 28,
          width: 28,
          decoration: BoxDecoration(
            color: FortiColors.accent.withValues(alpha: 0.14),
            shape: BoxShape.circle,
            border: Border.all(
              color: FortiColors.accent.withValues(alpha: 0.35),
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            number,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: FortiColors.accent,
            ),
          ),
        ),
        const SizedBox(width: 15),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: FortiColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                body,
                style: const TextStyle(
                  fontSize: 12.5,
                  height: 1.55,
                  color: FortiColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
