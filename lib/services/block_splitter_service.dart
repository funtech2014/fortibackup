import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/backup_block_model.dart';
import 'agent_log.dart';
import 'crypto_service.dart';
import 'entropy_service.dart';

/// What happened to a single block during a run.
enum BlockOutcome {
  /// Hash already present in the estate; no binary was uploaded.
  deduplicated,

  /// Encrypted and pushed to cold storage.
  uploaded,

  /// Tripped the entropy heuristic and was never committed.
  quarantined,

  /// Could not be read or uploaded. Recorded, not fatal.
  failed,
}

/// Per-block result, aggregated into a [FileBackupReport].
class BlockResult {
  const BlockResult({
    required this.index,
    required this.hash,
    required this.plainSize,
    required this.outcome,
    required this.entropy,
    this.uploadedBytes = 0,
    this.error,
  });

  final int index;
  final String hash;
  final int plainSize;
  final BlockOutcome outcome;
  final double entropy;

  /// Ciphertext bytes actually transferred. Zero for dedup hits.
  final int uploadedBytes;
  final String? error;

  bool get isQuarantined => outcome == BlockOutcome.quarantined;

  @override
  String toString() =>
      'BlockResult(#$index, ${hash.substring(0, 8)}, ${outcome.name})';
}

/// Aggregate outcome of processing one file.
class FileBackupReport {
  FileBackupReport({required this.path, required this.blocks, this.error});

  final String path;
  final List<BlockResult> blocks;

  /// Set when the file could not be processed at all (locked, deleted, denied).
  final String? error;

  bool get halted => blocks.any((BlockResult b) => b.isQuarantined);
  bool get skipped => error != null;

  int get logicalBytes =>
      blocks.fold(0, (int sum, BlockResult b) => sum + b.plainSize);

  int get uploadedBytes =>
      blocks.fold(0, (int sum, BlockResult b) => sum + b.uploadedBytes);

  int get dedupHits => blocks
      .where((BlockResult b) => b.outcome == BlockOutcome.deduplicated)
      .length;

  /// Manifest entry: every block address in file order.
  List<String> get blockHashes => blocks
      .where((BlockResult b) => b.outcome != BlockOutcome.failed)
      .map((BlockResult b) => b.hash)
      .toList(growable: false);
}

/// Splits files into content-addressed blocks, scans them for ransomware, and
/// commits the survivors to Supabase.
///
/// The pipeline per block is: read -> SHA-256 -> entropy scan -> dedup check ->
/// encrypt -> upload. Blocks are streamed one at a time so a 50 GB file costs
/// the same memory as a 4 MB one.
class BlockSplitterService {
  BlockSplitterService({
    SupabaseClient? client,
    this.blockSize = defaultBlockSize,
    this.blocksTable = 'backup_blocks',
    this.quarantineTable = 'quarantine_alerts',
    this.bucket = 'blocks',
    this.entropyThreshold = EntropyService.anomalyThreshold,
  }) {
    // Supabase may be absent (no config, CI, offline). The service still runs
    // and reports results; it simply cannot persist them.
    try {
      _client = client ?? Supabase.instance.client;
    } catch (e) {
      _client = null;
      _log.warn(_scope, 'Supabase unavailable, dedup index disabled ($e)');
    }
  }

  /// 4 MB strikes the usual balance: small enough that edits to a large file
  /// only invalidate a little, large enough that per-block overhead stays low.
  static const int defaultBlockSize = 4 * 1024 * 1024;

  static const String _scope = 'BlockSplitter';

  final int blockSize;

  /// Deduplication index. Defaults to the table the web console reads.
  final String blocksTable;
  final String quarantineTable;

  /// Storage bucket; objects land at `{bucket}/{user_id}/{sha256}.bin`.
  final String bucket;
  final double entropyThreshold;

  SupabaseClient? _client;

  final AgentLog _log = AgentLog.instance;

  /// Hashes confirmed present in the estate during this process's lifetime.
  ///
  /// Only load-bearing when Supabase is unreachable: [_claimExistingBlock]
  /// falls back to this set so dedup still works within a single run even
  /// with no backend to ask.
  final Set<String> _knownHashes = <String>{};

  /// Emitted as each block finishes, for progress reporting.
  final StreamController<BlockResult> _progress =
      StreamController<BlockResult>.broadcast();

  Stream<BlockResult> get progress => _progress.stream;

  /// Number of hashes cached from earlier lookups.
  int get cachedHashCount => _knownHashes.length;

  /// Processes one file end to end.
  ///
  /// Halts at the first quarantined block, as required: if ransomware is
  /// mid-encryption, the remaining blocks are presumed poisoned too and
  /// uploading them would push corruption into cold storage.
  Future<FileBackupReport> processFile(
    File file, {
    required String secretKey,
    String deviceName = '',
    void Function(BlockResult)? onBlock,
  }) async {
    final String path = file.path;
    final List<BlockResult> results = <BlockResult>[];

    // Derive the AES key once per file rather than per block; PBKDF2 at 120k
    // iterations would otherwise dominate the run time.
    final Uint8List keyBytes;
    try {
      keyBytes = CryptoService.deriveKeyBytes(secretKey);
    } on CryptoFailure catch (e) {
      _log.error(_scope, 'Key derivation failed: ${e.message}');
      return FileBackupReport(
        path: path,
        blocks: results,
        error: 'Key derivation failed: ${e.message}',
      );
    }

    RandomAccessFile? handle;
    try {
      // Locked-file handling: opening read-only still throws if another
      // process holds an exclusive lock, so this is the guard that matters.
      handle = await file.open();
    } catch (e) {
      final String reason = _describeFileError(e);
      _log.warn(_scope, 'Skipping ${_short(path)}: $reason');
      return FileBackupReport(path: path, blocks: results, error: reason);
    }

    try {
      final int totalBytes = await handle.length();
      final int expectedBlocks = totalBytes == 0
          ? 0
          : ((totalBytes + blockSize - 1) ~/ blockSize);
      _log.info(
        _scope,
        'Splitting ${_short(path)} '
        '(${formatBytes(totalBytes)}, $expectedBlocks blocks)',
      );

      int index = 0;
      while (true) {
        final Uint8List chunk;
        try {
          chunk = await handle.read(blockSize);
        } catch (e) {
          final String reason = _describeFileError(e);
          _log.warn(
            _scope,
            'Read failed at block $index of ${_short(path)}: $reason',
          );
          results.add(
            BlockResult(
              index: index,
              hash: '',
              plainSize: 0,
              outcome: BlockOutcome.failed,
              entropy: 0,
              error: reason,
            ),
          );
          break;
        }

        if (chunk.isEmpty) break; // EOF

        final BlockResult result = await _processBlock(
          bytes: chunk,
          index: index,
          sourcePath: path,
          deviceName: deviceName,
          keyBytes: keyBytes,
        );

        results.add(result);
        onBlock?.call(result);
        if (!_progress.isClosed) _progress.add(result);

        if (result.isQuarantined) {
          _log.error(
            _scope,
            'Halting ${_short(path)} at block $index - '
            'entropy ${result.entropy.toStringAsFixed(2)} exceeds '
            '${entropyThreshold.toStringAsFixed(1)}',
          );
          break;
        }

        index++;
        if (chunk.length < blockSize) break; // Short read means EOF.
      }
    } catch (e) {
      final String reason = _describeFileError(e);
      _log.error(_scope, 'Aborted ${_short(path)}: $reason');
      return FileBackupReport(path: path, blocks: results, error: reason);
    } finally {
      try {
        await handle.close();
      } catch (_) {
        // Nothing useful to do if the handle is already gone.
      }
    }

    return FileBackupReport(path: path, blocks: results);
  }

  /// Hash -> scan -> dedup -> encrypt -> upload for a single chunk.
  Future<BlockResult> _processBlock({
    required Uint8List bytes,
    required int index,
    required String sourcePath,
    required String deviceName,
    required Uint8List keyBytes,
  }) async {
    final String hash = CryptoService.computeSha256(bytes);
    final EntropyReading reading = EntropyService.analyse(
      bytes,
      threshold: entropyThreshold,
    );

    // 1. Ransomware heuristic, before anything is written anywhere - unless
    // an operator already looked at this exact content and explicitly
    // allowed it (see `_wasApprovedByOperator`), in which case honour that
    // decision and fall through to the normal upload path below. Content is
    // what's hashed, so "this exact hash" really does mean "the same bytes
    // that were reviewed", not a guess.
    if (reading.isAnomalous) {
      if (!await _wasApprovedByOperator(hash)) {
        await _recordQuarantine(
          hash: hash,
          sourcePath: sourcePath,
          deviceName: deviceName,
          sizeBytes: bytes.length,
          reading: reading,
        );
        return BlockResult(
          index: index,
          hash: hash,
          plainSize: bytes.length,
          outcome: BlockOutcome.quarantined,
          entropy: reading.score,
        );
      }
      _log.info(
        _scope,
        'Block $index ${_shortHash(hash)} previously allowed by an '
        'operator - uploading despite H=${reading.score.toStringAsFixed(2)}',
      );
    }

    // 2. Source-side deduplication.
    try {
      if (await _claimExistingBlock(hash)) {
        _log.debug(
          _scope,
          'Block $index ${_shortHash(hash)} deduplicated '
          '(${formatBytes(bytes.length)} saved)',
        );
        return BlockResult(
          index: index,
          hash: hash,
          plainSize: bytes.length,
          outcome: BlockOutcome.deduplicated,
          entropy: reading.score,
        );
      }
    } catch (e) {
      // A dedup lookup failure must not abort the backup; re-uploading a block
      // we already hold wastes bandwidth but is otherwise harmless.
      _log.warn(_scope, 'Dedup lookup failed for ${_shortHash(hash)}: $e');
    }

    // 3. Encrypt, then upload the ciphertext.
    try {
      final Uint8List sealed = CryptoService.encryptBlockWithKey(
        bytes,
        keyBytes,
      );
      await _uploadBlock(hash: hash, sealed: sealed);
      await _registerBlock(
        hash: hash,
        sourcePath: sourcePath,
        deviceName: deviceName,
        sizeBytes: bytes.length,
        reading: reading,
      );
      _knownHashes.add(hash);

      _log.debug(
        _scope,
        'Block $index ${_shortHash(hash)} uploaded '
        '(${formatBytes(sealed.length)} ciphertext, '
        'H=${reading.score.toStringAsFixed(2)})',
      );
      return BlockResult(
        index: index,
        hash: hash,
        plainSize: bytes.length,
        outcome: BlockOutcome.uploaded,
        entropy: reading.score,
        uploadedBytes: sealed.length,
      );
    } catch (e) {
      _log.error(_scope, 'Block $index ${_shortHash(hash)} failed: $e');
      return BlockResult(
        index: index,
        hash: hash,
        plainSize: bytes.length,
        outcome: BlockOutcome.failed,
        entropy: reading.score,
        error: e.toString(),
      );
    }
  }

  /// True when a `backup_blocks` row exists for this exact content, was once
  /// quarantined, and an operator has since cleared it via "Allow" in the
  /// console (`DashboardProvider.releaseFromQuarantine`, which sets
  /// `is_quarantined: false`).
  ///
  /// Without this check the entropy gate above would re-quarantine the same
  /// file on every future scan forever - the score is deterministic on
  /// content, so nothing about a plain flag flip in Postgres would ever
  /// change what the agent computes locally. This is what makes "Allow"
  /// actually result in an upload instead of just clearing a flag no one
  /// reads.
  Future<bool> _wasApprovedByOperator(String hash) async {
    if (_client == null) return false;
    try {
      final Map<String, dynamic>? row = await _client!
          .from(blocksTable)
          .select('is_quarantined')
          .eq('id', hash)
          .maybeSingle();
      return row != null && row['is_quarantined'] == false;
    } catch (e) {
      _log.warn(_scope, 'Approval lookup failed for ${_shortHash(hash)}: $e');
      return false;
    }
  }

  /// Returns true when the hash already exists, having bumped its refCount.
  ///
  /// `claim_block` is a single atomic `UPDATE ... RETURNING` on the server
  /// (see `supabase/migrations/0001_init.sql`), so several machines backing
  /// up the same block concurrently cannot lose an increment the way an
  /// unguarded read-then-write would.
  Future<bool> _claimExistingBlock(String hash) async {
    final bool knownLocally = _knownHashes.contains(hash);
    if (_client == null) return knownLocally;

    try {
      final Object? result = await _client!.rpc(
        'claim_block',
        params: <String, Object?>{'p_hash': hash},
      );
      final bool existed = result == true;
      if (existed) _knownHashes.add(hash);
      return existed;
    } catch (e) {
      _log.warn(_scope, 'Dedup claim failed for ${_shortHash(hash)}: $e');
      return knownLocally;
    }
  }

  /// Storage object name for a block, scoped to the signed-in account.
  ///
  /// The prefix is what keeps two accounts from destroying each other's data.
  /// A block's name used to be derived from its content alone, so the same
  /// file backed up by two people resolved to one object - and since each
  /// account encrypts with its own passphrase, whoever uploaded second
  /// overwrote the first account's ciphertext with bytes it could never
  /// decrypt. The storage policies in 0007_per_account_isolation.sql enforce
  /// this same prefix server-side.
  String? _objectPath(String hash) {
    final String? uid = _client?.auth.currentUser?.id;
    if (uid == null) return null;
    return '$uid/$hash.bin';
  }

  /// Uploads ciphertext to `{bucket}/{user_id}/{hash}.bin`.
  Future<void> _uploadBlock({
    required String hash,
    required Uint8List sealed,
  }) async {
    if (_client == null) {
      _log.debug(_scope, 'Storage disabled, skipping upload of $hash');
      return;
    }
    final String? path = _objectPath(hash);
    if (path == null) {
      _log.error(
        _scope,
        'Not signed in - refusing to upload $hash. Blocks are stored per '
        'account and there is no account to store this one under.',
      );
      return;
    }
    await _client!.storage
        .from(bucket)
        .uploadBinary(
          path,
          sealed,
          fileOptions: const FileOptions(
            contentType: 'application/octet-stream',
            // Content-addressed objects are immutable, so they cache forever.
            cacheControl: '31536000',
            upsert: true,
          ),
        );
  }

  /// Writes the dedup index entry for a newly uploaded block.
  Future<void> _registerBlock({
    required String hash,
    required String sourcePath,
    required String deviceName,
    required int sizeBytes,
    required EntropyReading reading,
  }) async {
    if (_client == null) return;

    final BackupBlock block = BackupBlock(
      id: hash,
      fileHash: hash,
      sizeBytes: sizeBytes,
      createdAt: DateTime.now(),
      entropyScore: reading.score,
      sourcePath: sourcePath,
      deviceName: deviceName,
    );

    // The row is keyed on (id, user_id) since 0007, so the conflict target
    // has to name both - the hash alone is no longer unique across accounts.
    // user_id is sent explicitly rather than left to the column default, so
    // the value the RLS `with check` tests is the one we actually intended.
    await _client!.from(blocksTable).upsert(<String, Object?>{
      'id': hash,
      'user_id': _client!.auth.currentUser?.id,
      ...block.toMap(),
      'ref_count': 1,
      'storage_path': _objectPath(hash),
      'last_seen_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'id,user_id');
  }

  /// Records a ransomware alert and marks the block quarantined.
  Future<void> _recordQuarantine({
    required String hash,
    required String sourcePath,
    required String deviceName,
    required int sizeBytes,
    required EntropyReading reading,
  }) async {
    _log.error(
      _scope,
      'QUARANTINE ${_short(sourcePath)} ${_shortHash(hash)} '
      'H=${reading.score.toStringAsFixed(3)} (${reading.classification})',
    );

    if (_client == null) return;

    // These are two independent writes, each in its own try, and the block
    // flag goes first on purpose. It used to share a single try with the
    // alert insert below, which meant anything that made the alert fail -
    // an RLS rejection, or a database trigger on quarantine_alerts erroring
    // out - skipped the block upsert entirely. The console reads
    // `backup_blocks.is_quarantined`, so the threat silently never appeared
    // in the Threats tab even though the agent had correctly detected it and
    // halted the file. Flagging the block is the safety-critical half: it is
    // what marks the content unrestorable. The alert is a notification.
    try {
      await _client!.from(blocksTable).upsert(<String, Object?>{
        'id': hash,
        'user_id': _client!.auth.currentUser?.id,
        'file_hash': hash,
        'size_bytes': sizeBytes,
        'is_quarantined': true,
        'entropy_score': reading.score,
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'source_path': sourcePath,
        'device_name': deviceName,
        'ref_count': 0,
      }, onConflict: 'id,user_id');
    } catch (e) {
      _log.error(_scope, 'Failed to flag quarantined block: $e');
    }

    try {
      await _client!.from(quarantineTable).insert(<String, Object?>{
        'file_hash': hash,
        'source_path': sourcePath,
        'device_name': deviceName,
        'size_bytes': sizeBytes,
        'entropy_score': reading.score,
        'threshold': reading.threshold,
        'classification': reading.classification,
        'resolved': false,
      });
    } catch (e) {
      _log.error(_scope, 'Failed to record quarantine alert: $e');
    }
  }

  /// Turns a raw IO error into something an operator can act on.
  String _describeFileError(Object error) {
    if (error is PathAccessException) {
      return 'Access denied or file locked by another process';
    }
    if (error is PathNotFoundException) {
      return 'File no longer exists';
    }
    if (error is FileSystemException) {
      final int? code = error.osError?.errorCode;
      // Win32: 32 = ERROR_SHARING_VIOLATION, 33 = ERROR_LOCK_VIOLATION.
      if (code == 32 || code == 33) {
        return 'File is locked by a system process';
      }
      if (code == 5) return 'Access denied';
      return error.osError?.message ?? error.message;
    }
    return error.toString();
  }

  String _short(String path) {
    final int cut = path.lastIndexOf(RegExp(r'[\\/]'));
    return cut == -1 ? path : path.substring(cut + 1);
  }

  String _shortHash(String hash) =>
      hash.length <= 10 ? hash : hash.substring(0, 10);

  void dispose() {
    _progress.close();
  }
}
