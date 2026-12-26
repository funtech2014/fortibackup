import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide Snapshot;

import '../models/backup_block_model.dart';
import '../models/snapshot_model.dart';

/// Streams the backup estate from Supabase and derives the headline metrics
/// shown across the web console.
///
/// Two tables are watched in real time:
///  * `snapshots` - one row per backup run.
///  * `backup_blocks` - one row per unique content-addressed block.
///
/// There is no sample-data fallback: an unconfigured or unreachable backend
/// surfaces as [errorMessage] with empty lists, and an empty-but-reachable
/// backend just means no device has checked in yet - both are real states,
/// not something to paper over with fabricated rows.
class DashboardProvider extends ChangeNotifier {
  DashboardProvider({SupabaseClient? client, bool autoStart = true}) {
    try {
      _db = client ?? Supabase.instance.client;
    } catch (e) {
      _db = null;
      debugPrint('DashboardProvider: Supabase unavailable ($e)');
    }
    if (autoStart) {
      _watchAuth();
      start();
    }
  }

  static const String snapshotsTable = 'snapshots';
  static const String blocksTable = 'backup_blocks';
  static const String quarantineTable = 'quarantine_alerts';

  /// Storage bucket holding encrypted block ciphertext.
  static const String blocksBucket = 'blocks';

  /// Recovery Point Objective the fleet is measured against.
  static const Duration rpoTarget = Duration(hours: 6);

  SupabaseClient? _db;
  StreamSubscription<List<Map<String, dynamic>>>? _snapSub;
  StreamSubscription<List<Map<String, dynamic>>>? _blockSub;
  StreamSubscription<List<Map<String, dynamic>>>? _alertSub;
  StreamSubscription<AuthState>? _authSub;

  /// Whose data is currently loaded, so an auth event that is not actually a
  /// change of account (a token refresh, say) does not churn the streams.
  String? _currentUserId;

  List<Snapshot> _snapshots = <Snapshot>[];
  List<BackupBlock> _blocks = <BackupBlock>[];
  bool _isLoading = true;
  String? _errorMessage;

  /// Fires once per row the first time it's seen - not on the initial
  /// snapshot of pre-existing rows, only for alerts raised after the app
  /// started watching. Consumed by the web console's in-app SnackBar and the
  /// desktop tray's native toast.
  final StreamController<Map<String, dynamic>> _newAlertCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  final Set<String> _seenAlertIds = <String>{};
  bool _alertsPrimed = false;

  Stream<Map<String, dynamic>> get newQuarantineAlerts => _newAlertCtrl.stream;

  List<Snapshot> get snapshots => List<Snapshot>.unmodifiable(_snapshots);
  List<BackupBlock> get blocks => List<BackupBlock>.unmodifiable(_blocks);
  bool get isLoading => _isLoading;

  /// True when there is no live Supabase connection at all - distinct from a
  /// reachable backend that simply has no rows yet.
  bool get hasBackend => _db != null;
  String? get errorMessage => _errorMessage;

  /// Attaches both real-time listeners.
  void start() {
    if (_db == null) {
      _fail('Supabase is not configured.');
      return;
    }

    _snapSub?.cancel();
    _blockSub?.cancel();
    _alertSub?.cancel();

    _snapSub = _db!
        .from(snapshotsTable)
        .stream(primaryKey: <String>['id'])
        .order('timestamp', ascending: false)
        .limit(200)
        .listen((List<Map<String, dynamic>> rows) {
          _snapshots = rows.map(Snapshot.fromRow).toList();
          _settle();
        }, onError: (Object error) => _fail(error.toString()));

    _blockSub = _db!
        .from(blocksTable)
        .stream(primaryKey: <String>['id'])
        .order('created_at', ascending: false)
        .limit(500)
        .listen((List<Map<String, dynamic>> rows) {
          _blocks = rows.map(BackupBlock.fromRow).toList();
          _settle();
        }, onError: (Object error) => _fail(error.toString()));

    _alertSub = _db!
        .from(quarantineTable)
        .stream(primaryKey: <String>['id'])
        .order('detected_at', ascending: false)
        .limit(50)
        .listen(
          _onAlertRows,
          onError: (Object error) =>
              debugPrint('DashboardProvider: alert stream error: $error'),
        );
  }

  /// First emission just seeds [_seenAlertIds] with whatever already existed;
  /// every emission after that is diffed against it so only alerts raised
  /// since the app started watching reach [newQuarantineAlerts].
  void _onAlertRows(List<Map<String, dynamic>> rows) {
    if (!_alertsPrimed) {
      _alertsPrimed = true;
      _seenAlertIds.addAll(
        rows.map((Map<String, dynamic> r) => r['id'] as String),
      );
      return;
    }
    for (final Map<String, dynamic> row in rows) {
      final String id = row['id'] as String;
      if (_seenAlertIds.add(id) && !_newAlertCtrl.isClosed) {
        _newAlertCtrl.add(row);
      }
    }
  }

  /// Re-subscribes whenever the signed-in account changes.
  ///
  /// This provider is built once at the app root, ABOVE the auth gate, and
  /// subscribes in its constructor. Without this listener the streams - and
  /// every row they had already emitted - outlive a sign-out: signing in as a
  /// different account left the previous account's snapshots and blocks
  /// sitting in `_snapshots` / `_blocks`, so a brand-new account appeared to
  /// show someone else's estate. Row-level security was never the problem;
  /// the client simply never re-queried under the new JWT.
  void _watchAuth() {
    try {
      _currentUserId = _db?.auth.currentUser?.id;
      _authSub = _db?.auth.onAuthStateChange.listen(_onAuthChanged);
    } catch (e) {
      debugPrint('DashboardProvider: auth stream unavailable ($e)');
    }
  }

  void _onAuthChanged(AuthState state) {
    final String? uid = state.session?.user.id;
    if (uid == _currentUserId) return;
    _currentUserId = uid;

    // Whoever was signed in before is gone; their rows must not linger for
    // even one frame under the next account.
    _snapshots = <Snapshot>[];
    _blocks = <BackupBlock>[];
    _seenAlertIds.clear();
    _alertsPrimed = false;

    if (uid == null) {
      _snapSub?.cancel();
      _blockSub?.cancel();
      _alertSub?.cancel();
      _snapSub = null;
      _blockSub = null;
      _alertSub = null;
      _isLoading = false;
      _errorMessage = null;
      notifyListeners();
      return;
    }

    _isLoading = true;
    notifyListeners();
    start(); // re-attach under the new account's JWT
  }

  /// Detaches and re-attaches the listeners.
  Future<void> refresh() async {
    _isLoading = true;
    notifyListeners();
    start();
  }

  void _settle() {
    _isLoading = false;
    _errorMessage = null;
    notifyListeners();
  }

  void _fail(String reason) {
    _isLoading = false;
    _errorMessage = reason;
    notifyListeners();
  }

  /// Seeds the provider directly, bypassing Supabase entirely. Test-only: lets
  /// unit tests exercise the metric calculations below without a live
  /// backend or a mocked [SupabaseClient].
  @visibleForTesting
  void debugSeed(List<Snapshot> snapshots, List<BackupBlock> blocks) {
    _snapshots = snapshots;
    _blocks = blocks;
    _isLoading = false;
    _errorMessage = null;
    notifyListeners();
  }

  // ---------------------------------------------------------------- metrics

  /// Bytes actually held in cold storage: every unique block counted once.
  int get totalBackedUpBytes {
    final Set<String> seen = <String>{};
    int total = 0;
    for (final BackupBlock b in _blocks) {
      if (b.isQuarantined) continue;
      if (seen.add(b.fileHash)) total += b.sizeBytes;
    }
    return total;
  }

  /// Bytes the estate *would* occupy if every snapshot stored its own copy.
  int get logicalBytes {
    final Map<String, int> sizeByHash = <String, int>{
      for (final BackupBlock b in _blocks) b.fileHash: b.sizeBytes,
    };
    int total = 0;
    for (final Snapshot s in _snapshots) {
      if (s.logicalBytes > 0) {
        total += s.logicalBytes;
        continue;
      }
      for (final String hash in s.blockHashes) {
        total += sizeByHash[hash] ?? 0;
      }
    }
    // A block that no snapshot references yet still occupies space.
    return total < totalBackedUpBytes ? totalBackedUpBytes : total;
  }

  /// Bytes never written thanks to block-level deduplication.
  int get dedupSavedBytes {
    final int saved = logicalBytes - totalBackedUpBytes;
    return saved > 0 ? saved : 0;
  }

  /// Deduplication ratio as a percentage of the logical footprint (0-100).
  double get dedupSavingsPercent {
    final int logical = logicalBytes;
    if (logical <= 0) return 0;
    return (dedupSavedBytes / logical) * 100;
  }

  /// Same figure as a 0.0-1.0 fraction, for progress indicators.
  double get dedupSavingsFraction =>
      (dedupSavingsPercent / 100).clamp(0.0, 1.0);

  /// Blocks currently withheld from cold storage. This is deliberately just
  /// [quarantinedBlocks].length and nothing else - a snapshot's stored
  /// `status` freezes at whatever happened during that run and never
  /// reverts, so adding flagged-snapshot count on top would double-count the
  /// same incident and never reach zero even after every block behind it has
  /// been resolved. See [effectiveStatus] for the same reasoning applied to
  /// how a single snapshot's badge is displayed.
  int get activeAlertsCount => quarantinedBlocks.length;

  List<BackupBlock> get quarantinedBlocks {
    final List<BackupBlock> list =
        _blocks.where((BackupBlock b) => b.isQuarantined).toList()..sort(
          (BackupBlock a, BackupBlock b) =>
              b.entropyScore.compareTo(a.entropyScore),
        );
    return list;
  }

  int get quarantinedBytes =>
      quarantinedBlocks.fold(0, (int sum, BackupBlock b) => sum + b.sizeBytes);

  int get totalFilesProtected =>
      _snapshots.fold(0, (int sum, Snapshot s) => sum + s.totalFiles);

  int get uniqueBlockCount =>
      _blocks.map((BackupBlock b) => b.fileHash).toSet().length;

  /// Every machine that has ever checked in, alphabetically.
  List<String> get devices {
    final Set<String> names = <String>{
      ..._snapshots.map((Snapshot s) => s.deviceName),
      ..._blocks
          .map((BackupBlock b) => b.deviceName)
          .where((String n) => n.isNotEmpty),
    };
    final List<String> list = names.toList()..sort();
    return list;
  }

  Snapshot? get latestSnapshot => _snapshots.isEmpty ? null : _snapshots.first;

  /// Time elapsed since the most recent successful backup anywhere.
  Duration? get timeSinceLastBackup {
    final Snapshot? latest = latestSnapshot;
    if (latest == null) return null;
    return DateTime.now().difference(latest.timestamp);
  }

  /// True while the fleet is inside its Recovery Point Objective window.
  bool get isWithinRpo {
    final Duration? since = timeSinceLastBackup;
    if (since == null) return false;
    return since <= rpoTarget;
  }

  /// How much of the RPO window has been consumed (0.0-1.0).
  double get rpoConsumedFraction {
    final Duration? since = timeSinceLastBackup;
    if (since == null) return 1.0;
    return (since.inSeconds / rpoTarget.inSeconds).clamp(0.0, 1.0);
  }

  String get rpoStatusLabel => isWithinRpo ? 'Within target' : 'Breached';

  /// Most recent runs first, capped at [limit].
  List<Snapshot> recentSnapshots({int limit = 8}) =>
      _snapshots.take(limit).toList();

  List<Snapshot> snapshotsForDevice(String device) => _snapshots
      .where((Snapshot s) => s.deviceName == device)
      .toList(growable: false);

  /// Resolves the block documents referenced by a snapshot manifest.
  List<BackupBlock> blocksForSnapshot(Snapshot snapshot) {
    final Map<String, BackupBlock> byHash = <String, BackupBlock>{
      for (final BackupBlock b in _blocks) b.fileHash: b,
    };
    return snapshot.blockHashes
        .map((String h) => byHash[h])
        .whereType<BackupBlock>()
        .toList(growable: false);
  }

  /// Newest snapshot that references each block hash, keyed by hash.
  ///
  /// A block that stays unresolved (e.g. the same malicious file still
  /// sitting in the watch folder) gets re-flagged on every scheduled run
  /// until an operator acts on it, so the same hash can show up in dozens of
  /// snapshots going back hours. Only the most recent of those is the one an
  /// operator would actually act on - this map is what lets [effectiveStatus]
  /// badge just that one instead of every historical snapshot that happened
  /// to include it too.
  Map<String, String> get _latestSnapshotIdForHash {
    final Map<String, String> latest = <String, String>{};
    // _snapshots arrives newest-first, so the first write per hash wins.
    for (final Snapshot s in _snapshots) {
      for (final String hash in s.blockHashes) {
        latest.putIfAbsent(hash, () => s.id);
      }
    }
    return latest;
  }

  /// What a snapshot's status badge should show *right now*, as opposed to
  /// [Snapshot.status], which is a frozen record of what happened during
  /// that run and never changes afterward.
  ///
  /// A snapshot flagged at backup time stays flagged forever in the stored
  /// row even after every block behind it is resolved (Allowed or Deleted in
  /// the Threats tab) - nothing ever writes a new status back. Recomputing
  /// live from the blocks it actually still references is what lets the
  /// badge clear once the underlying threat genuinely has been dealt with.
  ///
  /// A still-unresolved block is only counted against the newest snapshot
  /// that references it ([_latestSnapshotIdForHash]) - otherwise every older
  /// snapshot that happened to include the same not-yet-resolved file (it
  /// gets rescanned and re-flagged on every run until someone deals with it)
  /// would keep showing "Threat found" too, long after it stopped being the
  /// actionable occurrence.
  SnapshotStatus effectiveStatus(Snapshot snapshot) {
    if (snapshot.status != SnapshotStatus.flagged) return snapshot.status;
    final Map<String, String> latestForHash = _latestSnapshotIdForHash;
    final bool stillFlagged = blocksForSnapshot(snapshot).any(
      (BackupBlock b) =>
          b.isQuarantined && latestForHash[b.fileHash] == snapshot.id,
    );
    return stillFlagged ? SnapshotStatus.flagged : SnapshotStatus.success;
  }

  // ---------------------------------------------------------------- actions

  /// Clears quarantine on a block, letting the agent re-upload it.
  Future<void> releaseFromQuarantine(String blockId) async {
    final int index = _blocks.indexWhere((BackupBlock b) => b.id == blockId);
    if (index == -1) return;

    _blocks[index] = _blocks[index].copyWith(isQuarantined: false);
    notifyListeners();

    if (_db == null) return;
    try {
      await _db!
          .from(blocksTable)
          .update(<String, Object?>{'is_quarantined': false})
          .eq('id', blockId);
    } catch (e) {
      debugPrint('releaseFromQuarantine failed: $e');
    }
  }

  /// Permanently drops a block from the estate, ciphertext included.
  ///
  /// Order matters: the storage object goes first, because deleting the index
  /// row first would strand the object as an orphan that
  /// `cleanup-orphaned-blocks` can no longer find (that sweep looks for rows
  /// with `ref_count <= 0`, so a missing row means the blob leaks forever).
  Future<void> purgeBlock(String blockId) async {
    final int index = _blocks.indexWhere((BackupBlock b) => b.id == blockId);
    // Same `{user_id}/{hash}.bin` layout the agent uploads to; deleting the
    // bare `{hash}.bin` would silently match nothing and strand the object.
    final String? uid = _db?.auth.currentUser?.id;
    final String? storagePath = (index == -1 || uid == null)
        ? null
        : '$uid/${_blocks[index].fileHash.isEmpty ? blockId : _blocks[index].fileHash}.bin';

    _blocks.removeWhere((BackupBlock b) => b.id == blockId);
    notifyListeners();

    if (_db == null) return;
    try {
      if (storagePath != null) {
        await _db!.storage.from(blocksBucket).remove(<String>[storagePath]);
      }
      await _db!.from(blocksTable).delete().eq('id', blockId);
    } catch (e) {
      debugPrint('purgeBlock failed: $e');
    }
  }

  /// Marks a snapshot as actively restoring. The agent picks this up and
  /// begins streaming blocks back to the target machine.
  Future<void> requestRestore(String snapshotId) async {
    final int index = _snapshots.indexWhere((Snapshot s) => s.id == snapshotId);
    if (index != -1) {
      _snapshots[index] = _snapshots[index].copyWith(
        status: SnapshotStatus.restoring,
      );
      notifyListeners();
    }

    if (_db == null) return;
    try {
      await _db!
          .from(snapshotsTable)
          .update(<String, Object?>{
            'status': SnapshotStatus.restoring.name,
            'restore_requested_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', snapshotId);
    } catch (e) {
      debugPrint('requestRestore failed: $e');
    }
  }

  /// Reverts the "restoring" flag [requestRestore] set, once the attempt
  /// finishes - successfully or not. Without this a failed or abandoned
  /// restore leaves the snapshot permanently stuck showing "Restoring".
  Future<void> finishRestore(String snapshotId, SnapshotStatus revertTo) async {
    final int index = _snapshots.indexWhere((Snapshot s) => s.id == snapshotId);
    if (index != -1) {
      _snapshots[index] = _snapshots[index].copyWith(status: revertTo);
      notifyListeners();
    }

    if (_db == null) return;
    try {
      await _db!
          .from(snapshotsTable)
          .update(<String, Object?>{'status': revertTo.name})
          .eq('id', snapshotId);
    } catch (e) {
      debugPrint('finishRestore failed: $e');
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _snapSub?.cancel();
    _blockSub?.cancel();
    _alertSub?.cancel();
    _newAlertCtrl.close();
    super.dispose();
  }
}

/// "4m ago", "2h ago", "3d ago" - compact relative time for dense tables.
String formatRelative(DateTime time) {
  final Duration diff = DateTime.now().difference(time);
  if (diff.isNegative) return 'scheduled';
  if (diff.inSeconds < 60) return '${diff.inSeconds}s ago';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 30) return '${diff.inDays}d ago';
  return '${(diff.inDays / 30).floor()}mo ago';
}

/// "2026-08-03 16:42" - stable, sortable, in the viewer's own local time.
///
/// Rows come back from Postgres as UTC instants; converting here (rather
/// than relying on the caller to remember to) is what keeps this matching
/// the wall clock the operator actually looked at, regardless of what
/// timezone the agent that recorded it was running in.
String formatTimestamp(DateTime time) {
  final DateTime local = time.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// "04:12:07" - for the agent's countdown.
String formatDuration(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final Duration safe = d.isNegative ? Duration.zero : d;
  return '${two(safe.inHours)}:${two(safe.inMinutes % 60)}:'
      '${two(safe.inSeconds % 60)}';
}
