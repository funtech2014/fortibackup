import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide Snapshot;

import '../models/backup_block_model.dart';
import '../models/snapshot_model.dart';
import 'agent_log.dart';
import 'block_splitter_service.dart';

/// Lifecycle phases of the local agent.
enum AgentState {
  /// Watching, waiting for the next scheduled run.
  idle,

  /// Enumerating the target directory.
  scanning,

  /// Hashing, entropy-scanning and sealing blocks.
  encrypting,

  /// Pushing ciphertext to cold storage.
  uploading,

  /// A block tripped the ransomware heuristic; run halted.
  alert;

  String get label => switch (this) {
    AgentState.idle => 'Idle',
    AgentState.scanning => 'Scanning',
    AgentState.encrypting => 'Encrypting',
    AgentState.uploading => 'Uploading',
    AgentState.alert => 'Alert',
  };

  bool get isRunning =>
      this == AgentState.scanning ||
      this == AgentState.encrypting ||
      this == AgentState.uploading;
}

/// Live progress of the current run.
class AgentProgress {
  const AgentProgress({
    this.state = AgentState.idle,
    this.filesTotal = 0,
    this.filesDone = 0,
    this.blocksProcessed = 0,
    this.dedupHits = 0,
    this.bytesUploaded = 0,
    this.logicalBytes = 0,
    this.currentFile = '',
    this.quarantinedPath,
  });

  final AgentState state;
  final int filesTotal;
  final int filesDone;
  final int blocksProcessed;
  final int dedupHits;
  final int bytesUploaded;
  final int logicalBytes;
  final String currentFile;

  /// Set when the run halted on a suspected ransomware block.
  final String? quarantinedPath;

  /// 0.0-1.0 across the file set. Falls back to 0 when the total is unknown.
  double get fraction =>
      filesTotal == 0 ? 0.0 : (filesDone / filesTotal).clamp(0.0, 1.0);

  /// Bytes never transferred thanks to deduplication.
  int get savedBytes {
    final int saved = logicalBytes - bytesUploaded;
    return saved > 0 ? saved : 0;
  }

  AgentProgress copyWith({
    AgentState? state,
    int? filesTotal,
    int? filesDone,
    int? blocksProcessed,
    int? dedupHits,
    int? bytesUploaded,
    int? logicalBytes,
    String? currentFile,
    String? quarantinedPath,
  }) {
    return AgentProgress(
      state: state ?? this.state,
      filesTotal: filesTotal ?? this.filesTotal,
      filesDone: filesDone ?? this.filesDone,
      blocksProcessed: blocksProcessed ?? this.blocksProcessed,
      dedupHits: dedupHits ?? this.dedupHits,
      bytesUploaded: bytesUploaded ?? this.bytesUploaded,
      logicalBytes: logicalBytes ?? this.logicalBytes,
      currentFile: currentFile ?? this.currentFile,
      quarantinedPath: quarantinedPath ?? this.quarantinedPath,
    );
  }
}

/// Summary of a completed run, mirrored into Supabase as a snapshot.
class BackupRunResult {
  const BackupRunResult({
    required this.snapshotId,
    required this.deviceName,
    required this.startedAt,
    required this.finishedAt,
    required this.filesProcessed,
    required this.blockHashes,
    required this.status,
    required this.bytesUploaded,
    required this.logicalBytes,
    this.skippedFiles = const <String>[],
    this.quarantinedPaths = const <String>[],
    this.files = const <SnapshotFile>[],
    this.addedPaths = const <String>[],
    this.removedPaths = const <String>[],
    this.modifiedPaths = const <String>[],
  });

  final String snapshotId;
  final String deviceName;
  final DateTime startedAt;
  final DateTime finishedAt;
  final int filesProcessed;
  final List<String> blockHashes;
  final SnapshotStatus status;
  final int bytesUploaded;
  final int logicalBytes;

  /// Files that were locked, deleted or unreadable.
  final List<String> skippedFiles;
  final List<String> quarantinedPaths;

  /// Per-file block ordering, in file order.
  ///
  /// A run's flat [blockHashes] concatenates every file's blocks with no
  /// boundaries, so on its own it cannot say where one file ends and the next
  /// begins. This is what lets a restore re-assemble byte-exact files, and
  /// what makes each snapshot an honest record of which files existed at that
  /// moment - including, by omission, the ones that had been deleted.
  final List<SnapshotFile> files;

  /// What changed in the watch folder since the previous run, by relative
  /// path. All three are empty on a first run (nothing to compare against)
  /// and on a halted run, where the manifest stops at the quarantined file
  /// and everything after it would be misreported as deleted.
  final List<String> addedPaths;
  final List<String> removedPaths;
  final List<String> modifiedPaths;

  bool get hasChanges =>
      addedPaths.isNotEmpty ||
      removedPaths.isNotEmpty ||
      modifiedPaths.isNotEmpty;

  Duration get duration => finishedAt.difference(startedAt);

  bool get isClean =>
      status == SnapshotStatus.success && quarantinedPaths.isEmpty;
}

/// Owns the backup cadence, the folder watcher and the run loop.
///
/// The scheduler decides *when* work happens; [BlockSplitterService] decides
/// what happens to each block. Keeping the two apart means the pipeline is
/// testable without timers and the cadence is testable without Supabase.
class AgentSchedulerService {
  AgentSchedulerService({
    BlockSplitterService? splitter,
    SupabaseClient? client,
    this.interval = defaultInterval,
    this.snapshotsTable = 'snapshots',
    this.debounce = defaultDebounce,
    String? deviceName,
  }) : _splitter = splitter ?? BlockSplitterService() {
    _deviceName = deviceName ?? Platform.localHostname;
    try {
      _db = client ?? Supabase.instance.client;
    } catch (e) {
      _db = null;
      _log.warn(_scope, 'Supabase unavailable, snapshots stay local ($e)');
    }
  }

  /// Cadence between automatic runs; matches the tray UI's countdown.
  static const Duration defaultInterval = Duration(hours: 4);

  /// Quiet period after a filesystem event before a run is triggered. Editors
  /// emit bursts of events per save, and backing up a half-written file is
  /// worse than waiting a few seconds.
  static const Duration defaultDebounce = Duration(seconds: 20);

  /// Files above this size are skipped; a multi-gigabyte VM image would stall
  /// the run and is better handled by a dedicated job.
  static const int maxFileBytes = 2 * 1024 * 1024 * 1024;

  static const String _scope = 'Scheduler';

  final BlockSplitterService _splitter;

  /// Cadence between automatic runs. Mutable via [setInterval] so the
  /// operator can change it after construction; [_armTimer] always reads the
  /// current value, so a change takes effect on the next arm.
  Duration interval;
  final Duration debounce;
  final String snapshotsTable;

  SupabaseClient? _db;
  final AgentLog _log = AgentLog.instance;

  late String _deviceName;
  String? _targetDirectory;
  String _secretKey = '';

  /// Manifest of the previous completed run, used to report what changed.
  /// Null until a run has completed or one has been read back from Supabase.
  List<SnapshotFile>? _lastManifest;

  Timer? _scheduleTimer;
  Timer? _debounceTimer;
  StreamSubscription<FileSystemEvent>? _watchSub;

  bool _paused = true;
  bool _running = false;
  DateTime? _lastRun;
  DateTime? _nextRun;
  AgentProgress _progress = const AgentProgress();

  final StreamController<AgentProgress> _progressCtrl =
      StreamController<AgentProgress>.broadcast();
  final StreamController<BackupRunResult> _runCtrl =
      StreamController<BackupRunResult>.broadcast();

  /// Emits on every state or counter change.
  Stream<AgentProgress> get progressStream => _progressCtrl.stream;

  /// Emits once per completed run.
  Stream<BackupRunResult> get runStream => _runCtrl.stream;

  AgentProgress get progress => _progress;
  AgentState get state => _progress.state;
  bool get isRunning => _running;
  bool get isPaused => _paused;
  String get deviceName => _deviceName;
  String? get targetDirectory => _targetDirectory;
  DateTime? get lastRun => _lastRun;
  DateTime? get nextRun => _nextRun;

  /// Time until the next automatic run, or null when paused.
  Duration? get untilNextRun {
    final DateTime? next = _nextRun;
    if (next == null || _paused) return null;
    final Duration remaining = next.difference(DateTime.now());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  /// Passphrase used to derive the AES key. Never persisted.
  set secretKey(String value) => _secretKey = value;
  bool get hasSecretKey => _secretKey.isNotEmpty;

  // --------------------------------------------------------------- lifecycle

  /// Picks the target directory (Documents by default) and starts watching.
  Future<void> initialize({String? directory, String? secretKey}) async {
    if (secretKey != null) _secretKey = secretKey;

    final String resolved = directory ?? await _defaultDirectory();
    await setTargetDirectory(resolved);
    _log.info(_scope, 'Agent initialised on $_deviceName -> $resolved');
  }

  /// Documents folder, falling back to the app support directory.
  Future<String> _defaultDirectory() async {
    try {
      final Directory docs = await getApplicationDocumentsDirectory();
      return docs.path;
    } catch (e) {
      _log.warn(_scope, 'Documents folder unavailable ($e)');
      try {
        return (await getApplicationSupportDirectory()).path;
      } catch (_) {
        return Directory.current.path;
      }
    }
  }

  /// Points the agent at a new folder and restarts the watcher.
  Future<void> setTargetDirectory(String path) async {
    final Directory dir = Directory(path);
    if (!await dir.exists()) {
      _log.error(_scope, 'Target directory does not exist: $path');
      return;
    }

    _targetDirectory = path;
    _log.info(_scope, 'Watching $path');
    await _restartWatcher();
  }

  /// Resumes the cadence and the watcher.
  void resumeScheduler() {
    if (!_paused) return;
    _paused = false;
    _armTimer();
    _log.info(
      _scope,
      'Scheduler resumed, next run in ${_formatDuration(interval)}',
    );
    _emit(_progress);
  }

  /// Suspends automatic runs. An in-flight run is allowed to finish.
  void pauseScheduler() {
    if (_paused) return;
    _paused = true;
    _scheduleTimer?.cancel();
    _debounceTimer?.cancel();
    _nextRun = null;
    _log.info(_scope, 'Scheduler paused');
    _emit(_progress);
  }

  /// Changes the cadence between automatic runs, re-arming immediately from
  /// now if the scheduler is currently active.
  void setInterval(Duration value) {
    interval = value;
    _log.info(_scope, 'Interval set to ${_formatDuration(interval)}');
    if (!_paused) _armTimer();
  }

  void _armTimer() {
    _scheduleTimer?.cancel();
    if (_paused) return;
    _nextRun = DateTime.now().add(interval);
    _scheduleTimer = Timer(interval, () {
      _log.info(_scope, 'Scheduled run triggered');
      startBackupNow();
    });
  }

  // ----------------------------------------------------------------- watcher

  Future<void> _restartWatcher() async {
    await _watchSub?.cancel();
    _watchSub = null;

    final String? path = _targetDirectory;
    if (path == null) return;

    try {
      _watchSub = Directory(path)
          .watch(recursive: true)
          .listen(
            _onFileSystemEvent,
            onError: (Object e) => _log.warn(_scope, 'Watcher error: $e'),
            cancelOnError: false,
          );
    } catch (e) {
      // Watching fails on some network shares and restricted folders; the
      // timed cadence still covers those.
      _log.warn(_scope, 'Cannot watch $path ($e). Falling back to schedule.');
    }
  }

  void _onFileSystemEvent(FileSystemEvent event) {
    if (_paused || _running) return;
    if (_isIgnored(event.path)) return;

    // Collapse the burst of events a single save produces into one run.
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, () {
      _log.info(_scope, 'Change detected in ${_short(event.path)}, backing up');
      startBackupNow();
    });
  }

  // --------------------------------------------------------------- execution

  /// Runs a backup immediately. Safe to call while one is already running -
  /// the second call is ignored rather than queued.
  Future<BackupRunResult?> startBackupNow() async {
    if (_running) {
      _log.warn(_scope, 'Run already in progress, ignoring request');
      return null;
    }
    final String? root = _targetDirectory;
    if (root == null) {
      _log.error(_scope, 'No target directory set');
      return null;
    }
    if (_secretKey.isEmpty) {
      _log.error(
        _scope,
        'No encryption passphrase configured, refusing to run',
      );
      return null;
    }

    _running = true;
    _scheduleTimer?.cancel();
    final DateTime startedAt = DateTime.now();

    _emit(
      const AgentProgress(
        state: AgentState.scanning,
        currentFile: 'Enumerating…',
      ),
    );
    _log.info(_scope, 'Backup started on $root');

    final List<String> blockHashes = <String>[];
    final List<SnapshotFile> manifest = <SnapshotFile>[];
    final List<String> skipped = <String>[];
    final List<String> quarantined = <String>[];
    int filesProcessed = 0;
    int bytesUploaded = 0;
    int logicalBytes = 0;
    int blocksProcessed = 0;
    int dedupHits = 0;

    try {
      final List<File> files = await _enumerate(root);
      _emit(_progress.copyWith(filesTotal: files.length));
      _log.info(_scope, '${files.length} candidate files');

      for (final File file in files) {
        _emit(
          _progress.copyWith(
            state: AgentState.encrypting,
            currentFile: _short(file.path),
          ),
        );

        final FileBackupReport report = await _splitter.processFile(
          file,
          secretKey: _secretKey,
          deviceName: _deviceName,
          onBlock: (BlockResult block) {
            blocksProcessed++;
            if (block.outcome == BlockOutcome.deduplicated) dedupHits++;
            if (block.outcome == BlockOutcome.uploaded) {
              bytesUploaded += block.uploadedBytes;
              _emit(
                _progress.copyWith(
                  state: AgentState.uploading,
                  blocksProcessed: blocksProcessed,
                  dedupHits: dedupHits,
                  bytesUploaded: bytesUploaded,
                ),
              );
            } else {
              _emit(
                _progress.copyWith(
                  blocksProcessed: blocksProcessed,
                  dedupHits: dedupHits,
                ),
              );
            }
          },
        );

        logicalBytes += report.logicalBytes;

        if (report.skipped) {
          skipped.add(file.path);
          continue;
        }

        // A quarantined file is isolated and the run carries on. It used to
        // `break` the whole loop, which meant one suspicious file silently
        // cost every remaining file its backup - the opposite of what backup
        // software should do when something is attacking the disk. Its hashes
        // still join blockHashes so the console can badge this snapshot as
        // flagged, but it is deliberately kept out of the manifest and the
        // processed count: it was never protected, and a restore must not try
        // to re-assemble it.
        if (report.halted) {
          blockHashes.addAll(report.blockHashes);
          quarantined.add(file.path);
          _emit(
            _progress.copyWith(
              state: AgentState.alert,
              quarantinedPath: file.path,
            ),
          );
          _log.error(
            _scope,
            'Quarantined ${_short(file.path)} - continuing with the rest',
          );
          continue;
        }

        blockHashes.addAll(report.blockHashes);
        manifest.add(
          SnapshotFile(
            relativePath: _relativePath(root, file.path),
            blockHashes: report.blockHashes,
            sizeBytes: report.logicalBytes,
          ),
        );
        filesProcessed++;

        _emit(
          _progress.copyWith(
            filesDone: filesProcessed,
            logicalBytes: logicalBytes,
          ),
        );
      }
    } catch (e) {
      _log.error(_scope, 'Run failed: $e');
    }

    final DateTime finishedAt = DateTime.now();
    final SnapshotStatus status = quarantined.isEmpty
        ? SnapshotStatus.success
        : SnapshotStatus.flagged;

    // Only meaningful for a complete run: a halted one stops at the
    // quarantined file, so every file after it is missing from the manifest
    // and would look deleted.
    List<String> added = const <String>[];
    List<String> removed = const <String>[];
    List<String> modified = const <String>[];
    if (quarantined.isEmpty) {
      final List<SnapshotFile>? previous = await _loadPreviousManifest();
      if (previous != null) {
        final Map<String, String> before = <String, String>{
          for (final SnapshotFile f in previous)
            f.relativePath: f.blockHashes.join(','),
        };
        final Map<String, String> after = <String, String>{
          for (final SnapshotFile f in manifest)
            f.relativePath: f.blockHashes.join(','),
        };
        added = after.keys.where((String k) => !before.containsKey(k)).toList()
          ..sort();
        removed =
            before.keys.where((String k) => !after.containsKey(k)).toList()
              ..sort();
        modified =
            after.keys
                .where(
                  (String k) => before.containsKey(k) && before[k] != after[k],
                )
                .toList()
              ..sort();
        if (added.isNotEmpty || removed.isNotEmpty || modified.isNotEmpty) {
          _log.info(
            _scope,
            'Changes since last run: ${added.length} added, '
            '${removed.length} removed, ${modified.length} modified',
          );
        }
      }
    }
    _lastManifest = manifest;

    final String snapshotId = _buildSnapshotId(startedAt);
    final BackupRunResult result = BackupRunResult(
      snapshotId: snapshotId,
      deviceName: _deviceName,
      startedAt: startedAt,
      finishedAt: finishedAt,
      filesProcessed: filesProcessed,
      blockHashes: blockHashes,
      status: status,
      bytesUploaded: bytesUploaded,
      logicalBytes: logicalBytes,
      skippedFiles: skipped,
      quarantinedPaths: quarantined,
      files: manifest,
      addedPaths: added,
      removedPaths: removed,
      modifiedPaths: modified,
    );

    await _recordSnapshot(result);

    _lastRun = finishedAt;
    _running = false;
    _emit(
      _progress.copyWith(
        state: quarantined.isEmpty ? AgentState.idle : AgentState.alert,
        filesDone: filesProcessed,
        logicalBytes: logicalBytes,
        currentFile: '',
      ),
    );
    _armTimer();

    _log.info(
      _scope,
      'Backup finished in ${_formatDuration(result.duration)} - '
      '$filesProcessed files, ${blockHashes.length} blocks, '
      '$dedupHits deduplicated, ${formatBytes(bytesUploaded)} uploaded'
      '${skipped.isEmpty ? '' : ', ${skipped.length} skipped'}',
    );

    if (!_runCtrl.isClosed) _runCtrl.add(result);
    return result;
  }

  /// Walks the target tree, skipping noise and oversized files.
  Future<List<File>> _enumerate(String root) async {
    final List<File> files = <File>[];
    try {
      final Stream<FileSystemEntity> entities = Directory(
        root,
      ).list(recursive: true, followLinks: false);

      await for (final FileSystemEntity entity in entities) {
        if (entity is! File) continue;
        if (_isIgnored(entity.path)) continue;
        try {
          final int size = await entity.length();
          if (size == 0) continue;
          if (size > maxFileBytes) {
            _log.warn(
              _scope,
              'Skipping ${_short(entity.path)} (${formatBytes(size)} '
              'exceeds the ${formatBytes(maxFileBytes)} limit)',
            );
            continue;
          }
          files.add(entity);
        } catch (e) {
          // stat() fails on files deleted mid-walk or held exclusively.
          _log.debug(_scope, 'Cannot stat ${_short(entity.path)}: $e');
        }
      }
    } catch (e) {
      _log.error(_scope, 'Enumeration failed under $root: $e');
    }
    return files;
  }

  /// The previous run's file manifest, or null when there is no previous run
  /// to compare against.
  ///
  /// Read back from Supabase rather than kept only in memory, so the change
  /// summary survives an agent restart - otherwise the first run after every
  /// launch would report nothing, which is exactly when an operator most
  /// wants to know what moved while the agent was off.
  Future<List<SnapshotFile>?> _loadPreviousManifest() async {
    if (_db == null) return _lastManifest;
    try {
      final List<dynamic> rows = await _db!
          .from(snapshotsTable)
          .select('files')
          .eq('device_name', _deviceName)
          .order('timestamp', ascending: false)
          .limit(1);
      if (rows.isEmpty) return _lastManifest;
      final Map<String, dynamic> row = Map<String, dynamic>.from(
        rows.first as Map<dynamic, dynamic>,
      );
      final List<dynamic> raw = row['files'] as List<dynamic>? ?? <dynamic>[];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map(
            (Map<dynamic, dynamic> e) =>
                SnapshotFile.fromMap(Map<String, dynamic>.from(e)),
          )
          .toList(growable: false);
    } catch (e) {
      _log.warn(_scope, 'Could not read previous manifest: $e');
      return _lastManifest;
    }
  }

  /// Path relative to the watch root, using forward slashes.
  ///
  /// Stored instead of the absolute path so a restore can rebuild the tree on
  /// any machine without dragging the operator's home directory along with
  /// it. Windows paths are compared case-insensitively, because the same
  /// folder legitimately arrives as both `C:\Data` and `c:\data`.
  String _relativePath(String root, String full) {
    String rel = full;
    if (full.length > root.length &&
        full.toLowerCase().startsWith(root.toLowerCase())) {
      rel = full.substring(root.length);
    }
    rel = rel.replaceAll(RegExp(r'[\\/]+'), '/');
    while (rel.startsWith('/')) {
      rel = rel.substring(1);
    }
    return rel.isEmpty ? full.replaceAll(RegExp(r'[\\/]+'), '/') : rel;
  }

  /// Paths never worth backing up: caches, VCS internals, OS scratch files.
  bool _isIgnored(String path) {
    final String lower = path.toLowerCase();
    const List<String> fragments = <String>[
      r'\.git\',
      '/.git/',
      r'\node_modules\',
      '/node_modules/',
      r'\build\',
      '/build/',
      r'\.dart_tool\',
      '/.dart_tool/',
      r'\appdata\local\temp\',
      r'\$recycle.bin\',
      '/.cache/',
    ];
    for (final String fragment in fragments) {
      if (lower.contains(fragment)) return true;
    }

    const List<String> suffixes = <String>[
      '.tmp',
      '.temp',
      '.lock',
      '.swp',
      '~',
      'thumbs.db',
      'desktop.ini',
      '.ds_store',
    ];
    for (final String suffix in suffixes) {
      if (lower.endsWith(suffix)) return true;
    }
    return false;
  }

  /// Writes the point-in-time manifest to Supabase.
  Future<void> _recordSnapshot(BackupRunResult result) async {
    if (_db == null) {
      _log.warn(
        _scope,
        'Supabase unavailable, snapshot ${result.snapshotId} '
        'kept in memory only',
      );
      return;
    }

    final Snapshot snapshot = Snapshot(
      id: result.snapshotId,
      deviceName: result.deviceName,
      timestamp: result.finishedAt,
      totalFiles: result.filesProcessed,
      blockHashes: result.blockHashes,
      status: result.status,
      logicalBytes: result.logicalBytes,
      files: result.files,
    );

    try {
      await _db!.from(snapshotsTable).upsert(<String, Object?>{
        'id': result.snapshotId,
        // Keyed on (id, user_id) since 0007 - see the block upserts in
        // BlockSplitterService for why both halves are sent explicitly.
        'user_id': _db!.auth.currentUser?.id,
        ...snapshot.toMap(),
        'started_at': result.startedAt.toUtc().toIso8601String(),
        'duration_ms': result.duration.inMilliseconds,
        'bytes_uploaded': result.bytesUploaded,
        'unique_blocks': result.blockHashes.toSet().length,
        'skipped_files': result.skippedFiles,
        'quarantined_paths': result.quarantinedPaths,
        'platform': Platform.operatingSystem,
        'os_version': Platform.operatingSystemVersion,
        'agent_version': agentVersion,
      }, onConflict: 'id,user_id');
      _log.info(_scope, 'Snapshot ${result.snapshotId} recorded');
    } catch (e) {
      _log.error(_scope, 'Failed to record snapshot: $e');
    }
  }

  /// `snap_20260804_0412` - sortable and human-readable.
  String _buildSnapshotId(DateTime at) {
    String two(int n) => n.toString().padLeft(2, '0');
    return 'snap_${at.year}${two(at.month)}${two(at.day)}_'
        '${two(at.hour)}${two(at.minute)}${two(at.second)}';
  }

  void _emit(AgentProgress next) {
    _progress = next;
    if (!_progressCtrl.isClosed) _progressCtrl.add(next);
  }

  String _short(String path) {
    final int cut = path.lastIndexOf(RegExp(r'[\\/]'));
    return cut == -1 ? path : path.substring(cut + 1);
  }

  String _formatDuration(Duration d) {
    if (d.inHours > 0) return '${d.inHours}h ${d.inMinutes % 60}m';
    if (d.inMinutes > 0) return '${d.inMinutes}m ${d.inSeconds % 60}s';
    return '${d.inSeconds}s';
  }

  Future<void> dispose() async {
    _scheduleTimer?.cancel();
    _debounceTimer?.cancel();
    await _watchSub?.cancel();
    await _progressCtrl.close();
    await _runCtrl.close();
    _splitter.dispose();
  }
}

/// Reported with every snapshot so the console can spot stale agents.
const String agentVersion = '1.0.0';
