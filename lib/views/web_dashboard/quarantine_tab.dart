import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/backup_block_model.dart';
import '../../providers/dashboard_provider.dart';
import '../../theme/app_theme.dart';

/// Files the agent refused to upload, awaiting an operator verdict.
///
/// Each row is a piece of a file whose randomness crossed
/// [BackupBlock.entropyThreshold] - the signature of a file that was
/// encrypted by something else before FortiBackup could read it.
class QuarantineTab extends StatelessWidget {
  const QuarantineTab({super.key});

  @override
  Widget build(BuildContext context) {
    final DashboardProvider dash = context.watch<DashboardProvider>();
    final List<BackupBlock> blocked = dash.quarantinedBlocks;

    if (dash.isLoading && blocked.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(34, 28, 34, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _QuarantineHeader(dash: dash),
          const SizedBox(height: 22),
          if (blocked.isEmpty)
            const _AllClearPanel()
          else
            Column(
              children: blocked
                  .map(
                    (BackupBlock b) => Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: _ThreatCard(block: b),
                    ),
                  )
                  .toList(),
            ),
        ],
      ),
    );
  }
}

class _QuarantineHeader extends StatelessWidget {
  const _QuarantineHeader({required this.dash});

  final DashboardProvider dash;

  @override
  Widget build(BuildContext context) {
    final int count = dash.quarantinedBlocks.length;
    final bool clear = count == 0;
    final Color accent = clear ? FortiColors.success : FortiColors.danger;

    return GlassCard(
      tint: clear ? null : FortiColors.danger,
      child: Row(
        children: <Widget>[
          IconBadge(
            icon: clear ? Icons.shield_outlined : Icons.gpp_bad_outlined,
            color: accent,
            size: 48,
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  clear
                      ? 'No threats detected'
                      : '$count suspicious file${count == 1 ? '' : 's'} '
                            'blocked',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 6),
                Text(
                  clear
                      ? 'Every file the agent scanned looked normal and was '
                            'safely backed up.'
                      : 'These were kept out of the cloud so they could not '
                            'overwrite your good backups. Review each one '
                            'below.',
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.55,
                    color: FortiColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (!clear) ...<Widget>[
            const SizedBox(width: 18),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Text(
                  formatBytes(dash.quarantinedBytes),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 3),
                const SectionLabel('never uploaded'),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _ThreatCard extends StatelessWidget {
  const _ThreatCard({required this.block});

  final BackupBlock block;

  Future<void> _allow(BuildContext context) async {
    final DashboardProvider dash = context.read<DashboardProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);

    final bool confirmed =
        await _confirm(
          context,
          title: 'Allow this file?',
          body:
              'The agent will upload '
              '${block.sourcePath.isEmpty ? 'this file' : _fileName(block.sourcePath)} '
              'to the cloud on its next run. Only do this if you know the '
              'file is meant to look like this - a zip, video or already-'
              'encrypted file, for example.',
          confirmLabel: 'Allow upload',
          danger: false,
        ) ??
        false;
    if (!confirmed) return;

    await dash.releaseFromQuarantine(block.id);
    messenger.showSnackBar(
      SnackBar(content: Text('${_fileName(block.sourcePath)} will be uploaded.')),
    );
  }

  Future<void> _purge(BuildContext context) async {
    final DashboardProvider dash = context.read<DashboardProvider>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);

    final bool confirmed =
        await _confirm(
          context,
          title: 'Delete this record?',
          body:
              'The record is removed and the agent will not try this file '
              'again. Your original file on the computer is not touched. '
              'This cannot be undone.',
          confirmLabel: 'Delete record',
          danger: true,
        ) ??
        false;
    if (!confirmed) return;

    await dash.purgeBlock(block.id);
    messenger.showSnackBar(
      SnackBar(content: Text('Removed ${_fileName(block.sourcePath)}.')),
    );
  }

  Future<bool?> _confirm(
    BuildContext context, {
    required String title,
    required String body,
    required String confirmLabel,
    required bool danger,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 400,
          child: Text(
            body,
            style: const TextStyle(
              fontSize: 13,
              height: 1.6,
              color: FortiColors.textSecondary,
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: danger
                ? FilledButton.styleFrom(
                    backgroundColor: FortiColors.danger,
                    foregroundColor: Colors.white,
                  )
                : null,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Color severity = FortiColors.forEntropy(block.entropyScore);

    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              IconBadge(icon: Icons.lock_outline, color: severity, size: 44),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      _fileName(block.sourcePath),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        color: FortiColors.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 5),
                    Text(
                      block.sourcePath.isEmpty
                          ? 'Location not recorded'
                          : block.sourcePath,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'Consolas',
                        color: FortiColors.textMuted,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              StatusPill(
                label: 'Looks encrypted',
                color: severity,
                icon: Icons.warning_amber_outlined,
              ),
            ],
          ),
          const SizedBox(height: 22),
          _RandomnessMeter(score: block.entropyScore),
          const SizedBox(height: 22),
          Wrap(
            spacing: 30,
            runSpacing: 14,
            children: <Widget>[
              _Fact(
                label: 'Computer',
                value: block.deviceName.isEmpty ? '—' : block.deviceName,
              ),
              _Fact(label: 'Size', value: block.readableSize),
              _Fact(label: 'Detected', value: formatRelative(block.createdAt)),
              _Fact(
                label: 'Fingerprint',
                value: block.shortHash,
                mono: true,
              ),
            ],
          ),
          const SizedBox(height: 20),
          const Divider(),
          const SizedBox(height: 18),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  block.looksEncrypted
                      ? 'This file is indistinguishable from random noise, '
                            'which is what ransomware output looks like. '
                            'Check the computer before allowing it.'
                      : 'Below the alert level — most likely a compressed '
                            'archive rather than a threat.',
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: FortiColors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 18),
              OutlinedButton.icon(
                onPressed: () => _purge(context),
                icon: const Icon(Icons.delete_outline, size: 17),
                label: const Text('Delete'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: FortiColors.danger,
                  side: BorderSide(
                    color: FortiColors.danger.withValues(alpha: 0.5),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: () => _allow(context),
                icon: const Icon(Icons.verified_outlined, size: 17),
                label: const Text('Allow'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _fileName(String path) {
    if (path.isEmpty) return 'Unnamed file';
    final List<String> parts = path.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? path : parts.last;
  }
}

/// Visualises where a randomness score sits on the 0-8 bits/byte scale.
class _RandomnessMeter extends StatelessWidget {
  const _RandomnessMeter({required this.score});

  final double score;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            const Expanded(
              child: LabelWithHint(
                label: 'Randomness',
                hint: 'Shannon entropy, bits per byte',
                labelStyle: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: FortiColors.textSecondary,
                ),
              ),
            ),
            Text(
              '${score.toStringAsFixed(2)} / 8.00',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: FortiColors.forEntropy(score),
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        MeterBar(
          fraction: (score / 8.0).clamp(0.0, 1.0),
          color: FortiColors.forEntropy(score),
          markerFraction: BackupBlock.entropyThreshold / 8.0,
          height: 10,
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            const Text(
              'Normal files',
              style: TextStyle(fontSize: 10.5, color: FortiColors.textMuted),
            ),
            const Spacer(),
            Text(
              'alert level ${BackupBlock.entropyThreshold.toStringAsFixed(1)}',
              style: const TextStyle(
                fontSize: 10.5,
                color: FortiColors.textMuted,
              ),
            ),
            const Spacer(),
            const Text(
              'Pure noise',
              style: TextStyle(fontSize: 10.5, color: FortiColors.textMuted),
            ),
          ],
        ),
      ],
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value, this.mono = false});

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionLabel(label),
        const SizedBox(height: 5),
        Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            fontFamily: mono ? 'Consolas' : null,
            color: FortiColors.textPrimary,
          ),
        ),
      ],
    );
  }
}

class _AllClearPanel extends StatelessWidget {
  const _AllClearPanel();

  @override
  Widget build(BuildContext context) {
    // Stretched to the full content width so it lines up with the header card
    // above it. Without this the parent Column's `crossAxisAlignment.start`
    // lets the card shrink to its intrinsic width and sit against the left
    // edge, which reads as a layout bug next to the full-width header.
    return SizedBox(
      width: double.infinity,
      child: GlassCard(
        padding: const EdgeInsets.symmetric(vertical: 68, horizontal: 24),
        child: Column(
          children: <Widget>[
            const IconBadge(
              icon: Icons.shield_outlined,
              color: FortiColors.success,
              size: 60,
            ),
            const SizedBox(height: 22),
            Text(
              'Everything looks clean',
              style: Theme.of(context).textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            // Capped so the sentence stays a readable measure instead of
            // stretching across an ultrawide monitor.
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                'Every file piece the agent scanned passed the ransomware '
                'check.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.6,
                  color: FortiColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
