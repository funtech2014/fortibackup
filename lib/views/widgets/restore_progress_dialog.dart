import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/snapshot_model.dart';
import '../../providers/dashboard_provider.dart' show formatTimestamp;
import '../../services/recovery_service.dart';
import '../../theme/app_theme.dart';

/// Modal that runs a restore and narrates its progress.
///
/// The restore is driven from here rather than from the tab so the dialog owns
/// the whole lifecycle: it cannot be dismissed mid-decrypt (which would leave
/// the stream listener orphaned), and the recovery clock starts on the same
/// frame the operator sees the first stage.
class RestoreProgressDialog extends StatefulWidget {
  const RestoreProgressDialog({
    super.key,
    required this.service,
    required this.snapshot,
    required this.secretKey,
    this.selectedPaths = const <String>{},
  });

  final RecoveryService service;
  final Snapshot snapshot;
  final String secretKey;
  final Set<String> selectedPaths;

  /// Opens the modal and resolves with the result, or null if it failed.
  static Future<RestoreResult?> show({
    required BuildContext context,
    required RecoveryService service,
    required Snapshot snapshot,
    required String secretKey,
    Set<String> selectedPaths = const <String>{},
  }) {
    return showDialog<RestoreResult>(
      context: context,
      // Blocks a stray click from tearing down an in-flight restore.
      barrierDismissible: false,
      builder: (BuildContext context) => RestoreProgressDialog(
        service: service,
        snapshot: snapshot,
        secretKey: secretKey,
        selectedPaths: selectedPaths,
      ),
    );
  }

  @override
  State<RestoreProgressDialog> createState() => _RestoreProgressDialogState();
}

class _RestoreProgressDialogState extends State<RestoreProgressDialog> {
  StreamSubscription<RestoreProgress>? _sub;
  Timer? _ticker;

  RestoreProgress _progress = const RestoreProgress(
    stage: RestoreStage.fetchingManifest,
  );
  RestoreResult? _result;
  String? _error;
  bool _keyFailure = false;

  /// Local clock so the elapsed readout keeps moving between stream ticks -
  /// a single large block can otherwise leave the timer looking frozen.
  final Stopwatch _clock = Stopwatch();

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _clock
      ..reset()
      ..start();

    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (mounted && _result == null && _error == null) setState(() {});
    });

    _sub = widget.service.progress.listen((RestoreProgress p) {
      if (mounted) setState(() => _progress = p);
    });

    _run();
  }

  Future<void> _run() async {
    try {
      final RestoreResult result = await widget.service.restoreSnapshot(
        snapshot: widget.snapshot,
        secretKey: widget.secretKey,
        selectedPaths: widget.selectedPaths,
      );
      _clock.stop();
      if (!mounted) return;
      setState(() => _result = result);
    } on RestoreFailure catch (e) {
      _clock.stop();
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _keyFailure = e.isKeyFailure;
        _progress = _progress.copyWith(stage: RestoreStage.failed);
      });
    } catch (e) {
      // Anything unexpected still has to reach the operator; a silent failure
      // here would look like a hung restore.
      _clock.stop();
      if (!mounted) return;
      setState(() {
        _error = 'Unexpected error during restore: $e';
        _progress = _progress.copyWith(stage: RestoreStage.failed);
      });
    } finally {
      _ticker?.cancel();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _ticker?.cancel();
    super.dispose();
  }

  Duration get _elapsed =>
      _result?.duration ??
      (_clock.elapsed > _progress.elapsed ? _clock.elapsed : _progress.elapsed);

  @override
  Widget build(BuildContext context) {
    final bool done = _result != null;
    final bool failed = _error != null;
    final Color accent = failed
        ? FortiColors.danger
        : done
        ? FortiColors.success
        : FortiColors.accent;

    return AlertDialog(
      contentPadding: const EdgeInsets.fromLTRB(28, 30, 28, 16),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // ---- Header --------------------------------------------------
              Row(
                children: <Widget>[
                  IconBadge(
                    icon: failed
                        ? Icons.error_outline
                        : done
                        ? Icons.verified_outlined
                        : Icons.restore,
                    color: accent,
                    size: 40,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          failed
                              ? 'Restore failed'
                              : done
                              ? 'Files restored'
                              : 'Restoring your files',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: FortiColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${widget.snapshot.deviceName} · '
                          '${formatTimestamp(widget.snapshot.timestamp)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: FortiColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 28),

              // ---- The ring ------------------------------------------------
              if (!failed)
                Center(
                  child: ProgressRing(
                    // Indeterminate until the piece count is known, otherwise
                    // the ring would sit at 0% during the manifest fetch.
                    value: done
                        ? 1.0
                        : (_progress.blocksTotal == 0
                              ? null
                              : _progress.fraction),
                    color: accent,
                    center: _RingCenter(
                      progress: _progress,
                      done: done,
                      accent: accent,
                    ),
                  ),
                )
              else
                _FailurePanel(message: _error!, keyFailure: _keyFailure),

              const SizedBox(height: 26),
              _StageList(progress: _progress, done: done, failed: failed),
              const SizedBox(height: 22),
              _MetricsStrip(
                elapsed: _elapsed,
                result: _result,
                progress: _progress,
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        if (!done && !failed)
          const Padding(
            padding: EdgeInsets.only(right: 8, bottom: 4),
            child: Text(
              'Keep this tab open…',
              style: TextStyle(fontSize: 12, color: FortiColors.textMuted),
            ),
          )
        else
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_result),
            child: Text(failed ? 'Close' : 'Done'),
          ),
      ],
    );
  }
}

/// What sits inside the ring: the headline percentage and the current stage.
class _RingCenter extends StatelessWidget {
  const _RingCenter({
    required this.progress,
    required this.done,
    required this.accent,
  });

  final RestoreProgress progress;
  final bool done;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final bool unknown = progress.blocksTotal == 0 && !done;
    final int percent = done ? 100 : (progress.fraction * 100).round();

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        if (unknown)
          Icon(Icons.search, size: 30, color: accent)
        else
          Text(
            '$percent%',
            style: TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w800,
              letterSpacing: -1.2,
              height: 1.0,
              color: accent,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        const SizedBox(height: 6),
        Text(
          done
              ? 'Complete'
              : unknown
              ? 'Preparing'
              : _shortStage(progress.stage),
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: FortiColors.textSecondary,
          ),
        ),
        if (!done && !unknown && progress.blocksTotal > 0) ...<Widget>[
          const SizedBox(height: 2),
          Text(
            '${progress.blocksDone}/${progress.blocksTotal} pieces',
            style: const TextStyle(
              fontSize: 10.5,
              color: FortiColors.textMuted,
            ),
          ),
        ],
      ],
    );
  }

  static String _shortStage(RestoreStage stage) => switch (stage) {
    RestoreStage.idle => 'Ready',
    RestoreStage.fetchingManifest => 'Preparing',
    RestoreStage.downloading => 'Downloading',
    RestoreStage.decrypting => 'Unlocking',
    RestoreStage.assembling => 'Saving',
    RestoreStage.complete => 'Complete',
    RestoreStage.failed => 'Failed',
  };
}

class _FailurePanel extends StatelessWidget {
  const _FailurePanel({required this.message, required this.keyFailure});

  final String message;
  final bool keyFailure;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: FortiColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: FortiColors.danger.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                keyFailure
                    ? Icons.key_off_outlined
                    : Icons.warning_amber_outlined,
                size: 17,
                color: FortiColors.danger,
              ),
              const SizedBox(width: 10),
              Text(
                keyFailure ? 'Wrong passphrase' : 'Restore stopped',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: FortiColors.danger,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            message,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.55,
              color: FortiColors.textSecondary,
            ),
          ),
          if (keyFailure) ...<Widget>[
            const SizedBox(height: 10),
            const Text(
              'Nothing was written to your computer. Re-enter the passphrase '
              'and try again.',
              style: TextStyle(
                fontSize: 12,
                height: 1.55,
                color: FortiColors.textMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The four stages, ticked off as the engine reports them.
class _StageList extends StatelessWidget {
  const _StageList({
    required this.progress,
    required this.done,
    required this.failed,
  });

  final RestoreProgress progress;
  final bool done;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final int blocks = progress.blocksTotal;
    final List<_StageSpec> stages = <_StageSpec>[
      const _StageSpec(RestoreStage.fetchingManifest, 'Finding your files'),
      _StageSpec(
        RestoreStage.downloading,
        blocks == 0
            ? 'Downloading from the cloud'
            : 'Downloading $blocks piece${blocks == 1 ? '' : 's'}',
      ),
      const _StageSpec(
        RestoreStage.decrypting,
        'Unlocking with your passphrase',
      ),
      _StageSpec(
        RestoreStage.assembling,
        progress.currentFile.isEmpty
            ? 'Rebuilding & saving'
            : 'Saving ${progress.currentFile}',
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: stages.map((_StageSpec spec) {
        final _StageState state = _stateFor(spec.stage);
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 20,
                height: 20,
                child: switch (state) {
                  _StageState.active => const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: FortiColors.accent,
                    ),
                  ),
                  _StageState.complete => const Icon(
                    Icons.check_circle,
                    size: 17,
                    color: FortiColors.success,
                  ),
                  _StageState.failed => const Icon(
                    Icons.cancel,
                    size: 17,
                    color: FortiColors.danger,
                  ),
                  _StageState.pending => const Icon(
                    Icons.radio_button_unchecked,
                    size: 16,
                    color: FortiColors.textMuted,
                  ),
                },
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Text(
                  spec.label,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: switch (state) {
                      _StageState.active => FortiColors.textPrimary,
                      _StageState.complete => FortiColors.textSecondary,
                      _StageState.failed => FortiColors.danger,
                      _StageState.pending => FortiColors.textMuted,
                    },
                    fontWeight: state == _StageState.active
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  /// Maps engine stage to per-row state.
  ///
  /// Download and decrypt interleave per block, so both count as reached once
  /// either has started; the operator sees them tick together, which is what
  /// is actually happening.
  _StageState _stateFor(RestoreStage stage) {
    if (done) return _StageState.complete;

    final int current = _rank(progress.stage);
    final int row = _rank(stage);

    if (failed) {
      if (row < current) return _StageState.complete;
      if (row == current) return _StageState.failed;
      return _StageState.pending;
    }

    if (row < current) return _StageState.complete;
    if (row == current) return _StageState.active;
    return _StageState.pending;
  }

  static int _rank(RestoreStage stage) => switch (stage) {
    RestoreStage.idle => 0,
    RestoreStage.fetchingManifest => 1,
    RestoreStage.downloading => 2,
    // Decrypt sits alongside download in the engine loop but reads as its own
    // step to the operator.
    RestoreStage.decrypting => 2,
    RestoreStage.assembling => 3,
    RestoreStage.complete => 4,
    RestoreStage.failed => 4,
  };
}

enum _StageState { pending, active, complete, failed }

class _StageSpec {
  const _StageSpec(this.stage, this.label);
  final RestoreStage stage;
  final String label;
}

/// Recovery time and transfer figures. The elapsed value is the headline
/// metric: it is the measured Recovery Time Objective for this restore.
class _MetricsStrip extends StatelessWidget {
  const _MetricsStrip({
    required this.elapsed,
    required this.result,
    required this.progress,
  });

  final Duration elapsed;
  final RestoreResult? result;
  final RestoreProgress progress;

  @override
  Widget build(BuildContext context) {
    final int blocks = result?.blocksFetched ?? progress.blocksDone;
    final int dedup = result?.dedupHits ?? progress.dedupHits;
    final int bytes = result?.bytesDownloaded ?? progress.bytesDownloaded;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: FortiColors.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: FortiColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const LabelWithHint(
            label: 'Time to recover',
            hint: 'recovery time objective',
            labelStyle: TextStyle(
              fontSize: 11,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w700,
              color: FortiColors.textMuted,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Text(
                _formatElapsed(elapsed),
                style: const TextStyle(
                  fontSize: 27,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.8,
                  color: FortiColors.accent,
                  height: 1.0,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              if (result != null)
                StatusPill(
                  // 60s is the product's stated recovery target for a single
                  // snapshot restore.
                  label: elapsed.inSeconds <= 60
                      ? 'Within target'
                      : 'Over target',
                  color: elapsed.inSeconds <= 60
                      ? FortiColors.success
                      : FortiColors.warning,
                  dense: true,
                ),
            ],
          ),
          const SizedBox(height: 15),
          const Divider(height: 1),
          const SizedBox(height: 13),
          Wrap(
            spacing: 24,
            runSpacing: 12,
            children: <Widget>[
              _Metric(label: 'Pieces fetched', value: '$blocks'),
              _Metric(label: 'Reused', value: '$dedup'),
              _Metric(label: 'Downloaded', value: _formatBytes(bytes)),
              if (result != null)
                _Metric(
                  label: 'Restored',
                  value:
                      '${result!.files.length} file(s) · '
                      '${_formatBytes(result!.restoredBytes)}',
                ),
            ],
          ),
        ],
      ),
    );
  }

  static String _formatElapsed(Duration d) {
    final int minutes = d.inMinutes;
    final int seconds = d.inSeconds % 60;
    final int tenths = (d.inMilliseconds % 1000) ~/ 100;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(minutes)}:${two(seconds)}.$tenths';
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const List<String> units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    double value = bytes.toDouble();
    int unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: const TextStyle(fontSize: 10.5, color: FortiColors.textMuted),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: FortiColors.textPrimary,
          ),
        ),
      ],
    );
  }
}
