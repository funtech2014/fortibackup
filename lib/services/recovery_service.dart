import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide Snapshot;

import '../models/backup_block_model.dart';
import '../models/snapshot_model.dart';
import 'crypto_service.dart';
import 'file_saver.dart';

/// Stage of a point-in-time restore, in the order the operator sees them.
enum RestoreStage {
  idle,
  fetchingManifest,
  downloading,
  decrypting,
  assembling,
  complete,
  failed;

  String get label => switch (this) {
    RestoreStage.idle => 'Ready',
    RestoreStage.fetchingManifest => 'Fetching snapshot manifest…',
    RestoreStage.downloading => 'Downloading & deduplicating blocks…',
    RestoreStage.decrypting => 'Decrypting AES-256 blocks…',
    RestoreStage.assembling => 'Re-assembling files…',
    RestoreStage.complete => 'Restored successfully!',
    RestoreStage.failed => 'Restore failed',
  };

  bool get isTerminal =>
      this == RestoreStage.complete || this == RestoreStage.failed;
}

/// A progress tick emitted while a restore runs.
@immutable
class RestoreProgress {
  const RestoreProgress({
    required this.stage,
    this.blocksTotal = 0,
    this.blocksDone = 0,
    this.filesTotal = 0,
    this.filesDone = 0,
    this.bytesDownloaded = 0,
    this.dedupHits = 0,
    this.currentFile = '',
    this.elapsed = Duration.zero,
    this.message,
  });

  final RestoreStage stage;

  /// Unique blocks that must be fetched, i.e. after deduplication.
  final int blocksTotal;
  final int blocksDone;
  final int filesTotal;
  final int filesDone;

  /// Ciphertext bytes pulled from Storage.
  final int bytesDownloaded;

  /// Block references served from the in-run cache instead of the network.
  final int dedupHits;

  final String currentFile;

  /// Time since the operator clicked Restore. This is the RTO measurement.
  final Duration elapsed;

  /// Failure detail, set when [stage] is [RestoreStage.failed].
  final String? message;

  /// 0.0-1.0 across the block set; the dominant cost of a restore.
  double get fraction {
    if (stage == RestoreStage.complete) return 1.0;
    if (blocksTotal == 0) return 0.0;
    return (blocksDone / blocksTotal).clamp(0.0, 1.0);
  }

  RestoreProgress copyWith({
    RestoreStage? stage,
    int? blocksTotal,
    int? blocksDone,
    int? filesTotal,
    int? filesDone,
    int? bytesDownloaded,
    int? dedupHits,
    String? currentFile,
    Duration? elapsed,
    String? message,
  }) {
    return RestoreProgress(
      stage: stage ?? this.stage,
      blocksTotal: blocksTotal ?? this.blocksTotal,
      blocksDone: blocksDone ?? this.blocksDone,
      filesTotal: filesTotal ?? this.filesTotal,
      filesDone: filesDone ?? this.filesDone,
      bytesDownloaded: bytesDownloaded ?? this.bytesDownloaded,
      dedupHits: dedupHits ?? this.dedupHits,
      currentFile: currentFile ?? this.currentFile,
      elapsed: elapsed ?? this.elapsed,
      message: message ?? this.message,
    );
  }
}

/// A file rebuilt from its blocks and handed to the browser.
class RestoredFile {
  const RestoredFile({
    required this.relativePath,
    required this.bytes,
    required this.fileName,
  });

  final String relativePath;
  final Uint8List bytes;
  final String fileName;

  int get sizeBytes => bytes.length;
}

/// Outcome of a completed restore, including the RTO measurement.
class RestoreResult {
  const RestoreResult({
    required this.snapshotId,
    required this.files,
    required this.blocksFetched,
    required this.dedupHits,
    required this.bytesDownloaded,
    required this.duration,
  });

  final String snapshotId;
  final List<RestoredFile> files;

  /// Unique blocks actually pulled over the network.
  final int blocksFetched;

  /// Repeat references satisfied from cache - the deduplication win.
  final int dedupHits;
  final int bytesDownloaded;

  /// Click-to-download-prompt wall time. This is the achieved RTO.
  final Duration duration;

  int get restoredBytes =>
      files.fold(0, (int sum, RestoredFile f) => sum + f.sizeBytes);

  /// "00:04.812" - RTO rendered for the metrics strip.
  String get rtoLabel {
    final int minutes = duration.inMinutes;
    final int seconds = duration.inSeconds % 60;
    final int millis = duration.inMilliseconds % 1000;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(minutes)}:${two(seconds)}.${millis.toString().padLeft(3, '0')}';
  }
}

/// Raised when a restore cannot complete.
///
/// [isKeyFailure] separates "you typed the wrong passphrase" - which the
/// operator can fix by retrying - from infrastructure faults, because the two
/// need very different messages in the UI.
class RestoreFailure implements Exception {
  const RestoreFailure(this.message, {this.isKeyFailure = false});

  final String message;
  final bool isKeyFailure;

  @override
  String toString() => 'RestoreFailure: $message';
}

/// Rebuilds original files from deduplicated, encrypted blocks.
///
/// The restore path is the mirror of the agent's backup path: fetch the
/// manifest, pull each unique ciphertext block once, decrypt it with the
/// operator's passphrase, then concatenate the plaintext in file order and
/// hand the result to the browser. Decryption happens entirely in the tab, so
/// the passphrase never reaches the server.
class RecoveryService {
  RecoveryService({
    SupabaseClient? client,
    FileSaver? fileSaver,
    this.snapshotsTable = 'snapshots',
    this.blocksTable = 'backup_blocks',
    this.bucket = 'blocks',
  }) : _fileSaver = fileSaver ?? const FileSaver() {
    // Supabase may be absent (tests, CI, misconfigured web build). The
    // service still constructs so the UI can surface a clean error instead
    // of crashing.
    try {
      _client = client ?? Supabase.instance.client;
    } catch (e) {
      _client = null;
      debugPrint('RecoveryService: Supabase unavailable ($e)');
    }
  }

  final String snapshotsTable;
  final String blocksTable;

  /// Objects live at `{bucket}/{sha256}.bin`.
  final String bucket;

  /// Ceiling on a single block download. A 4 MB block that has not arrived in
  /// two minutes indicates a stalled connection, not a slow one.
  static const Duration blockDownloadTimeout = Duration(minutes: 2);

  /// Ceiling on a manifest/block-index lookup. These are single-row or
  /// small-page reads, so a stall past this is a stuck connection, not a
  /// slow query - without this, a network stall left the restore dialog
  /// spinning on "Fetching snapshot manifest…" forever with no feedback.
  static const Duration manifestQueryTimeout = Duration(seconds: 15);

  SupabaseClient? _client;
  final FileSaver _fileSaver;

  final StreamController<RestoreProgress> _progress =
      StreamController<RestoreProgress>.broadcast();

  /// Progress ticks for the UI's stage modal.
  Stream<RestoreProgress> get progress => _progress.stream;

  // ------------------------------------------------------------- manifest

  /// Reads the block manifest and path structure recorded in [snapshotId].
  ///
  /// Prefers the per-file manifest written by the agent. Older snapshots only
  /// carry a flat block list, so those fall back to grouping blocks by the
  /// `sourcePath` recorded on each block row - which recovers the paths
  /// but cannot recover intra-file ordering for multi-block files.
  Future<List<SnapshotFile>> fetchSnapshotTree(String snapshotId) async {
    if (_client == null) {
      throw const RestoreFailure(
        'Supabase is not available in this build, so the snapshot manifest '
        'cannot be read.',
      );
    }

    final Map<String, dynamic>? row;
    try {
      row = await _client!
          .from(snapshotsTable)
          .select()
          .eq('id', snapshotId)
          .maybeSingle()
          .timeout(manifestQueryTimeout);
    } on TimeoutException {
      throw RestoreFailure(
        'Timed out reading snapshot $snapshotId after '
        '${manifestQueryTimeout.inSeconds}s. Check your connection and retry.',
      );
    } catch (e) {
      throw RestoreFailure('Could not read snapshot $snapshotId: $e');
    }

    if (row == null) {
      throw RestoreFailure('Snapshot $snapshotId no longer exists.');
    }

    final Snapshot snapshot = Snapshot.fromMap(snapshotId, row);
    if (snapshot.hasFileManifest) return snapshot.files;

    return _reconstructTreeFromBlocks(snapshot);
  }

  /// Best-effort manifest for snapshots written before `files` existed.
  Future<List<SnapshotFile>> _reconstructTreeFromBlocks(
    Snapshot snapshot,
  ) async {
    final List<String> hashes = snapshot.blockHashes.toSet().toList();
    if (hashes.isEmpty) return const <SnapshotFile>[];

    final Map<String, BackupBlock> byHash = <String, BackupBlock>{};
    bool anyPageFailed = false;

    // Page through the set so a large manifest cannot build one enormous
    // `in` filter.
    const int pageSize = 200;
    for (int i = 0; i < hashes.length; i += pageSize) {
      final List<String> page = hashes.sublist(
        i,
        i + pageSize > hashes.length ? hashes.length : i + pageSize,
      );
      try {
        final List<Map<String, dynamic>> rows = await _client!
            .from(blocksTable)
            .select()
            .inFilter('id', page)
            .timeout(manifestQueryTimeout);
        for (final Map<String, dynamic> row in rows) {
          final BackupBlock block = BackupBlock.fromRow(row);
          byHash[block.fileHash.isEmpty ? block.id : block.fileHash] = block;
        }
      } catch (e) {
        anyPageFailed = true;
        debugPrint('RecoveryService: block lookup page failed ($e)');
      }
    }

    // A failed lookup and a snapshot with no matching blocks both leave
    // byHash empty; only the former is worth a specific error, since the
    // latter is legitimately "nothing to restore".
    if (byHash.isEmpty && anyPageFailed) {
      throw const RestoreFailure(
        'Could not read the block index - the network request failed or '
        'timed out. Check your connection and retry.',
      );
    }

    // Group in manifest order so a file's blocks stay adjacent and ordered
    // as far as the flat list allows.
    final Map<String, List<String>> byPath = <String, List<String>>{};
    final Map<String, int> sizeByPath = <String, int>{};

    for (final String hash in snapshot.blockHashes) {
      final BackupBlock? block = byHash[hash];
      // A block with no document is unrestorable; skipping it here means the
      // download stage never fails on a hash that was never uploaded.
      if (block == null) continue;
      if (block.isQuarantined) continue;

      final String path = block.sourcePath.isEmpty
          ? 'restored/$hash.bin'
          : block.sourcePath;
      byPath.putIfAbsent(path, () => <String>[]).add(hash);
      sizeByPath[path] = (sizeByPath[path] ?? 0) + block.sizeBytes;
    }

    return byPath.entries
        .map(
          (MapEntry<String, List<String>> e) => SnapshotFile(
            relativePath: e.key,
            blockHashes: e.value,
            sizeBytes: sizeByPath[e.key] ?? 0,
          ),
        )
        .toList(growable: false);
  }

  // -------------------------------------------------------------- restore

  /// Restores [snapshot] and triggers a browser download for each file.
  ///
  /// [selectedPaths] limits the restore to specific files; empty means the
  /// whole snapshot. [secretKey] is the operator's passphrase and is used
  /// only in memory.
  ///
  /// Throws [RestoreFailure]; a wrong passphrase surfaces with
  /// [RestoreFailure.isKeyFailure] set rather than as a silent empty file.
  Future<RestoreResult> restoreSnapshot({
    required Snapshot snapshot,
    required String secretKey,
    Set<String> selectedPaths = const <String>{},
    bool triggerDownload = true,
  }) async {
    final Stopwatch clock = Stopwatch()..start();

    if (secretKey.trim().isEmpty) {
      throw const RestoreFailure(
        'A decryption passphrase is required to restore this snapshot.',
        isKeyFailure: true,
      );
    }

    RestoreProgress state = RestoreProgress(
      stage: RestoreStage.fetchingManifest,
      elapsed: clock.elapsed,
    );
    _emit(state);

    // ---- Stage 1: manifest -------------------------------------------------
    List<SnapshotFile> files = snapshot.hasFileManifest
        ? snapshot.files
        : await fetchSnapshotTree(snapshot.id);

    if (selectedPaths.isNotEmpty) {
      files = files
          .where((SnapshotFile f) => selectedPaths.contains(f.relativePath))
          .toList(growable: false);
    }

    if (files.isEmpty) {
      throw const RestoreFailure(
        'This snapshot has no restorable files. Its blocks may have been '
        'purged or quarantined.',
      );
    }

    // Deriving the key once costs one PBKDF2 pass instead of one per block;
    // at 120k iterations that is the difference between a snappy restore and
    // a visibly stalled one. The async variant uses WebCrypto in the browser,
    // where the pure-Dart derivation would block the UI thread for tens of
    // seconds.
    final Uint8List keyBytes;
    try {
      keyBytes = await CryptoService.deriveKeyBytesAsync(secretKey);
    } on CryptoFailure catch (e) {
      throw RestoreFailure(
        'Could not derive a key from that passphrase: ${e.message}',
        isKeyFailure: true,
      );
    }

    // Unique across the whole run: a block referenced by three files is
    // downloaded and decrypted once. This is deduplication paying off on the
    // way back out, not just on the way in.
    final Set<String> uniqueHashes = <String>{
      for (final SnapshotFile f in files) ...f.blockHashes,
    };

    state = state.copyWith(
      stage: RestoreStage.downloading,
      blocksTotal: uniqueHashes.length,
      filesTotal: files.length,
      elapsed: clock.elapsed,
    );
    _emit(state);

    final Map<String, Uint8List> plainByHash = <String, Uint8List>{};
    int bytesDownloaded = 0;
    int blocksDone = 0;

    // ---- Stages 2 & 3: download, then decrypt ------------------------------
    for (final String hash in uniqueHashes) {
      final Uint8List sealed = await _downloadBlock(hash);
      bytesDownloaded += sealed.length;

      state = state.copyWith(
        stage: RestoreStage.decrypting,
        bytesDownloaded: bytesDownloaded,
        elapsed: clock.elapsed,
      );
      _emit(state);

      final Uint8List plain;
      try {
        plain = await CryptoService.decryptBlockWithKeyAsync(sealed, keyBytes);
      } on CryptoFailure catch (e) {
        // GCM tag mismatch is indistinguishable from tampering by design, but
        // in practice it is nearly always the wrong passphrase. Fail loudly
        // here rather than writing a corrupt file to the operator's disk.
        throw RestoreFailure(
          'Decryption failed on block ${_shortHash(hash)}. The passphrase is '
          'incorrect, or this block was tampered with. (${e.message})',
          isKeyFailure: true,
        );
      }

      plainByHash[hash] = plain;
      blocksDone++;

      state = state.copyWith(
        stage: RestoreStage.downloading,
        blocksDone: blocksDone,
        elapsed: clock.elapsed,
      );
      _emit(state);
    }

    // ---- Stage 4: re-assemble and hand to the browser ----------------------
    state = state.copyWith(
      stage: RestoreStage.assembling,
      elapsed: clock.elapsed,
    );
    _emit(state);

    final List<RestoredFile> restored = <RestoredFile>[];
    int dedupHits = 0;
    int filesDone = 0;

    for (final SnapshotFile file in files) {
      state = state.copyWith(
        currentFile: file.fileName,
        elapsed: clock.elapsed,
      );
      _emit(state);

      // Concatenate in manifest order; index 0 first. Pre-sizing the buffer
      // avoids repeatedly reallocating for a large file.
      int total = 0;
      final List<Uint8List> parts = <Uint8List>[];
      for (final String hash in file.blockHashes) {
        final Uint8List? plain = plainByHash[hash];
        if (plain == null) {
          throw RestoreFailure(
            'Block ${_shortHash(hash)} for ${file.relativePath} is missing '
            'from cold storage; the file cannot be rebuilt.',
          );
        }
        parts.add(plain);
        total += plain.length;
      }

      final Uint8List assembled = Uint8List(total);
      int offset = 0;
      for (final Uint8List part in parts) {
        assembled.setRange(offset, offset + part.length, part);
        offset += part.length;
      }

      // Every reference beyond the first to a given block was served from the
      // cache rather than the network.
      dedupHits += file.blockHashes.length - file.blockHashes.toSet().length;

      restored.add(
        RestoredFile(
          relativePath: file.relativePath,
          bytes: assembled,
          fileName: file.fileName,
        ),
      );

      filesDone++;
      state = state.copyWith(filesDone: filesDone, elapsed: clock.elapsed);
      _emit(state);
    }

    if (triggerDownload) {
      await _deliver(restored, snapshot);
    }

    clock.stop();

    final RestoreResult result = RestoreResult(
      snapshotId: snapshot.id,
      files: restored,
      blocksFetched: uniqueHashes.length,
      dedupHits: dedupHits,
      bytesDownloaded: bytesDownloaded,
      duration: clock.elapsed,
    );

    _emit(
      state.copyWith(
        stage: RestoreStage.complete,
        blocksDone: uniqueHashes.length,
        filesDone: restored.length,
        dedupHits: dedupHits,
        currentFile: '',
        elapsed: clock.elapsed,
      ),
    );

    return result;
  }

  /// Hands rebuilt files to the browser as downloads.
  Future<void> _deliver(List<RestoredFile> files, Snapshot snapshot) async {
    if (files.isEmpty) return;

    if (files.length == 1) {
      final RestoredFile only = files.first;
      await _fileSaver.save(fileName: only.fileName, bytes: only.bytes);
      return;
    }

    // Browsers throttle or silently drop rapid successive download prompts,
    // so space them out rather than firing the whole set in one tick.
    for (final RestoredFile file in files) {
      await _fileSaver.save(fileName: file.fileName, bytes: file.bytes);
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
  }

  /// Pulls one encrypted block from `{bucket}/{user_id}/{hash}.bin`.
  Future<Uint8List> _downloadBlock(String hash) async {
    if (_client == null) {
      throw const RestoreFailure(
        'Supabase Storage is not available in this build, so encrypted '
        'blocks cannot be downloaded.',
      );
    }

    // Must mirror BlockSplitterService._objectPath: blocks live under the
    // owning account's folder, so a restore can only ever read its own
    // ciphertext (the storage policies enforce this server-side too).
    final String? uid = _client!.auth.currentUser?.id;
    if (uid == null) {
      throw const RestoreFailure(
        'You are signed out, so encrypted blocks cannot be downloaded. '
        'Sign in and try the restore again.',
      );
    }
    final String path = '$uid/$hash.bin';
    try {
      final Uint8List data = await _client!.storage
          .from(bucket)
          .download(path)
          .timeout(blockDownloadTimeout);

      if (data.isEmpty) {
        throw RestoreFailure('Block $bucket/$path is empty in cold storage.');
      }
      return data;
    } on RestoreFailure {
      rethrow;
    } on TimeoutException {
      throw RestoreFailure(
        'Timed out downloading block ${_shortHash(hash)} after '
        '${blockDownloadTimeout.inSeconds}s.',
      );
    } on StorageException catch (e) {
      if (e.statusCode == '404') {
        throw RestoreFailure(
          'Block ${_shortHash(hash)} is missing from cold storage. It may '
          'have been reclaimed after every snapshot referencing it was '
          'deleted.',
        );
      }
      if (e.statusCode == '403') {
        throw const RestoreFailure(
          'This account is not permitted to read encrypted blocks. Check the '
          'Storage bucket policies.',
        );
      }
      throw RestoreFailure(
        'Storage error while fetching ${_shortHash(hash)}: ${e.message}',
      );
    } catch (e) {
      throw RestoreFailure('Could not download block ${_shortHash(hash)}: $e');
    }
  }

  void _emit(RestoreProgress progress) {
    if (!_progress.isClosed) _progress.add(progress);
  }

  static String _shortHash(String hash) =>
      hash.length <= 10 ? hash : '${hash.substring(0, 10)}…';

  void dispose() {
    _progress.close();
  }
}
