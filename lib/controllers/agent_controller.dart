import 'dart:async';

import 'package:flutter/foundation.dart';

import '../services/agent_log.dart';
import '../services/agent_scheduler_service.dart';
import '../services/crypto_service.dart';

/// UI-facing facade over the agent's background engine.
///
/// The tray view binds to this and nothing else: it owns the
/// [AgentSchedulerService], mirrors its streams into notifier state, and keeps
/// a rolling tail of the execution log. Everything here is defensive - the
/// agent must never take the desktop app down, so failures surface as state
/// rather than exceptions.
class AgentController extends ChangeNotifier {
  AgentController({AgentSchedulerService? scheduler, bool autoStart = false})
    : _scheduler = scheduler ?? AgentSchedulerService() {
    _progressSub = _scheduler.progressStream.listen(
      _onProgress,
      onError: (Object e) => _fail('Progress stream error: $e'),
    );
    _runSub = _scheduler.runStream.listen(
      _onRunFinished,
      onError: (Object e) => _fail('Run stream error: $e'),
    );

    // Mirror log lines so the tray can render them without polling.
    _log.addListener(_onLogEntry);

    // Repaints the countdown once a second while the schedule is armed.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_paused && !isRunning) notifyListeners();
    });

    if (autoStart) unawaited(initialize());
  }

  static const String _scope = 'AgentController';

  /// Lines kept for the tray's activity feed.
  static const int logTailLength = 40;

  final AgentSchedulerService _scheduler;
  final AgentLog _log = AgentLog.instance;

  StreamSubscription<AgentProgress>? _progressSub;
  StreamSubscription<BackupRunResult>? _runSub;
  Timer? _ticker;

  AgentProgress _progress = const AgentProgress();
  BackupRunResult? _lastResult;
  final List<AgentLogEntry> _logTail = <AgentLogEntry>[];

  bool _initialized = false;
  bool _paused = true;
  String? _errorMessage;

  // ------------------------------------------------------------------ state

  AgentProgress get progress => _progress;
  AgentState get state => _progress.state;
  bool get isRunning => _scheduler.isRunning;
  bool get isPaused => _paused;
  bool get isInitialized => _initialized;
  String? get errorMessage => _errorMessage;

  String get deviceName => _scheduler.deviceName;
  String? get targetDirectory => _scheduler.targetDirectory;
  DateTime? get lastRun => _scheduler.lastRun;
  DateTime? get nextRun => _scheduler.nextRun;
  Duration? get untilNextRun => _scheduler.untilNextRun;
  bool get hasSecretKey => _scheduler.hasSecretKey;
  Duration get interval => _scheduler.interval;

  BackupRunResult? get lastResult => _lastResult;

  /// Newest first.
  List<AgentLogEntry> get logTail => List<AgentLogEntry>.unmodifiable(_logTail);

  /// True once a run has been halted by the ransomware heuristic.
  bool get hasAlert => _progress.state == AgentState.alert;

  /// Path that tripped the heuristic, if any.
  String? get alertPath => _progress.quarantinedPath;

  /// Short line for the tray header, e.g. "Encrypting · report.docx".
  String get statusLine {
    if (hasAlert) {
      final String? path = alertPath;
      return path == null ? 'Ransomware signature detected' : 'Halted on $path';
    }
    if (!_progress.state.isRunning) {
      return _paused ? 'Paused' : 'Watching for changes';
    }
    final String file = _progress.currentFile;
    return file.isEmpty
        ? _progress.state.label
        : '${_progress.state.label} · $file';
  }

  // -------------------------------------------------------------- lifecycle

  /// Prepares the agent: validates the passphrase, resolves the watch folder,
  /// and arms the schedule.
  ///
  /// [secretKey] is held in memory only. Passing an empty one leaves the agent
  /// initialised but unable to run, which is surfaced through [hasSecretKey].
  Future<void> initialize({String? directory, String? secretKey}) async {
    try {
      if (secretKey != null && secretKey.isNotEmpty) {
        if (!CryptoService.selfTest(secretKey)) {
          _fail('Encryption self-test failed; refusing to arm the agent.');
          return;
        }
        _scheduler.secretKey = secretKey;
      }

      await _scheduler.initialize(directory: directory);
      _initialized = true;
      _errorMessage = null;
      _log.info(_scope, 'Controller ready');
    } catch (e) {
      _fail('Initialisation failed: $e');
      return;
    }
    notifyListeners();
  }

  /// Sets the passphrase after the fact, e.g. once the operator has signed in.
  bool setSecretKey(String secretKey) {
    if (secretKey.isEmpty) {
      _fail('Passphrase cannot be empty.');
      return false;
    }
    if (!CryptoService.selfTest(secretKey)) {
      _fail('Encryption self-test failed for the supplied passphrase.');
      return false;
    }
    _scheduler.secretKey = secretKey;
    _errorMessage = null;
    _log.info(_scope, 'Passphrase accepted');
    notifyListeners();
    return true;
  }

  /// Changes how often automatic runs fire.
  void setInterval(Duration value) {
    _scheduler.setInterval(value);
    _log.info(_scope, 'Backup frequency set to every ${value.inMinutes}m');
    notifyListeners();
  }

  /// Repoints the watcher at [path].
  Future<void> setTargetDirectory(String path) async {
    try {
      await _scheduler.setTargetDirectory(path);
      _errorMessage = null;
    } catch (e) {
      _fail('Could not watch $path: $e');
      return;
    }
    notifyListeners();
  }

  /// Triggers a run immediately.
  Future<BackupRunResult?> startBackupNow() async {
    if (isRunning) return null;
    if (!hasSecretKey) {
      _fail('Set an encryption passphrase before running a backup.');
      return null;
    }

    _errorMessage = null;
    notifyListeners();

    try {
      return await _scheduler.startBackupNow();
    } catch (e) {
      _fail('Backup failed: $e');
      return null;
    }
  }

  /// Suspends automatic runs and the watcher.
  void pauseScheduler() {
    _scheduler.pauseScheduler();
    _paused = true;
    notifyListeners();
  }

  /// Re-arms the cadence.
  void resumeScheduler() {
    _scheduler.resumeScheduler();
    _paused = false;
    notifyListeners();
  }

  void togglePaused() => _paused ? resumeScheduler() : pauseScheduler();

  /// Dismisses the alert banner. The quarantine record in Supabase stands;
  /// only the local UI state is cleared.
  void acknowledgeAlert() {
    if (!hasAlert) return;
    _progress = _progress.copyWith(state: AgentState.idle);
    _log.info(_scope, 'Alert acknowledged by operator');
    notifyListeners();
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    notifyListeners();
  }

  // ---------------------------------------------------------------- plumbing

  void _onProgress(AgentProgress progress) {
    _progress = progress;
    notifyListeners();
  }

  void _onRunFinished(BackupRunResult result) {
    _lastResult = result;
    if (!result.isClean) {
      _errorMessage =
          'Backup halted: ${result.quarantinedPaths.length} file(s) '
          'matched the ransomware heuristic.';
    }
    notifyListeners();
  }

  void _onLogEntry(AgentLogEntry entry) {
    _logTail.insert(0, entry);
    if (_logTail.length > logTailLength) {
      _logTail.removeRange(logTailLength, _logTail.length);
    }
    notifyListeners();
  }

  void _fail(String message) {
    _errorMessage = message;
    _log.error(_scope, message);
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _log.removeListener(_onLogEntry);
    unawaited(_progressSub?.cancel());
    unawaited(_runSub?.cancel());
    unawaited(_scheduler.dispose());
    super.dispose();
  }
}
