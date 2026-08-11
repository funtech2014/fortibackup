import 'package:flutter/material.dart';

import 'backup_block_model.dart';

/// Outcome of a single backup run.
enum SnapshotStatus {
  /// Every block was hashed, scanned and committed.
  success,

  /// At least one block tripped the entropy heuristic and was quarantined.
  flagged,

  /// A point-in-time restore is currently reading from this snapshot.
  restoring;

  static SnapshotStatus fromName(String? value) {
    return SnapshotStatus.values.firstWhere(
      (SnapshotStatus s) => s.name == value,
      orElse: () => SnapshotStatus.success,
    );
  }

  String get label => switch (this) {
    SnapshotStatus.success => 'Success',
    SnapshotStatus.flagged => 'Flagged',
    SnapshotStatus.restoring => 'Restoring',
  };

  IconData get icon => switch (this) {
    SnapshotStatus.success => Icons.verified_user_outlined,
    SnapshotStatus.flagged => Icons.gpp_maybe_outlined,
    SnapshotStatus.restoring => Icons.restore_outlined,
  };

  Color get color => switch (this) {
    SnapshotStatus.success => const Color(0xFF2ED47A),
    SnapshotStatus.flagged => const Color(0xFFFF5C5C),
    SnapshotStatus.restoring => const Color(0xFF3D9CFF),
  };
}

/// One file inside a snapshot, and the ordered blocks it is made of.
///
/// [blockHashes] order *is* the file: block 0 followed by block 1 and so on.
/// A snapshot's flat `blockHashes` list cannot express this, because it
/// concatenates every file's blocks with no boundaries - so a restore that
/// only had the flat list could not tell where one file ends and the next
/// begins. This entry is what makes re-assembly possible.
class SnapshotFile {
  const SnapshotFile({
    required this.relativePath,
    required this.blockHashes,
    this.sizeBytes = 0,
  });

  /// Path relative to the agent's watched root, using forward slashes.
  final String relativePath;

  /// Block addresses in file order. Duplicates are legitimate: a file with
  /// two identical chunks stores one block and references it twice.
  final List<String> blockHashes;

  /// Plaintext size of the original file.
  final int sizeBytes;

  /// Trailing path segment, used as the browser download name.
  String get fileName {
    final List<String> parts = relativePath.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? relativePath : parts.last;
  }

  factory SnapshotFile.fromMap(Map<String, dynamic> map) {
    return SnapshotFile(
      relativePath: (map['relative_path'] as String?) ?? '',
      blockHashes: (map['block_hashes'] as List<dynamic>? ?? <dynamic>[])
          .map((dynamic e) => e.toString())
          .toList(growable: false),
      sizeBytes: (map['size_bytes'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'relative_path': relativePath,
    'block_hashes': blockHashes,
    'size_bytes': sizeBytes,
  };

  @override
  String toString() =>
      'SnapshotFile($relativePath, ${blockHashes.length} blocks)';
}

/// An immutable point-in-time view of one machine's watched folders.
///
/// A snapshot owns no data itself; it is a manifest of [blockHashes] pointing
/// at shared [BackupBlock]s, which is why restoring is cheap and why the same
/// block can be referenced by many snapshots.
class Snapshot {
  const Snapshot({
    required this.id,
    required this.deviceName,
    required this.timestamp,
    required this.totalFiles,
    required this.blockHashes,
    this.status = SnapshotStatus.success,
    this.logicalBytes = 0,
    this.bytesUploaded = 0,
    this.files = const <SnapshotFile>[],
  });

  /// Supabase row id.
  final String id;

  final String deviceName;

  final DateTime timestamp;

  final int totalFiles;

  /// SHA-256 addresses of every block in this snapshot, duplicates included.
  /// The duplicates are exactly what deduplication reclaims.
  final List<String> blockHashes;

  final SnapshotStatus status;

  /// Size of the source data before deduplication. Zero means "unknown",
  /// in which case the dashboard derives it from the referenced blocks.
  final int logicalBytes;

  /// Ciphertext bytes actually sent to storage during this run - excludes
  /// every block that hit the dedup shortcut, whether the match was earlier
  /// in this same run or from a previous backup entirely. This is what
  /// "how much did deduplication save on this run" actually means; comparing
  /// unique-vs-total block counts only catches duplicates within the one
  /// run and misses the far more common case of re-backing up an unchanged
  /// file.
  final int bytesUploaded;

  /// Per-file block ordering, required to re-assemble a restore.
  ///
  /// Empty for snapshots written before the manifest existed; the recovery
  /// engine falls back to grouping blocks by their recorded source path.
  final List<SnapshotFile> files;

  int get totalBlocks => blockHashes.length;

  int get uniqueBlocks => blockHashes.toSet().length;

  /// True when this snapshot can be restored byte-exactly.
  bool get hasFileManifest => files.isNotEmpty;

  String get shortId => id.length <= 8 ? id : id.substring(0, 8);

  factory Snapshot.fromMap(String id, Map<String, dynamic> map) {
    return Snapshot(
      id: id,
      deviceName: (map['device_name'] as String?) ?? 'Unknown device',
      timestamp: _readTimestamp(map['timestamp']),
      totalFiles: (map['total_files'] as num?)?.toInt() ?? 0,
      blockHashes: (map['block_hashes'] as List<dynamic>? ?? <dynamic>[])
          .map((dynamic e) => e.toString())
          .toList(growable: false),
      status: SnapshotStatus.fromName(map['status'] as String?),
      logicalBytes: (map['logical_bytes'] as num?)?.toInt() ?? 0,
      bytesUploaded: (map['bytes_uploaded'] as num?)?.toInt() ?? 0,
      files: (map['files'] as List<dynamic>? ?? <dynamic>[])
          .whereType<Map<dynamic, dynamic>>()
          .map(
            (Map<dynamic, dynamic> e) =>
                SnapshotFile.fromMap(Map<String, dynamic>.from(e)),
          )
          .toList(growable: false),
    );
  }

  /// Builds from a Supabase/Postgrest row, which already carries `id`.
  factory Snapshot.fromRow(Map<String, dynamic> row) =>
      Snapshot.fromMap((row['id'] as String?) ?? '', row);

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'device_name': deviceName,
      'timestamp': timestamp.toUtc().toIso8601String(),
      'total_files': totalFiles,
      'block_hashes': blockHashes,
      'status': status.name,
      'logical_bytes': logicalBytes,
      'files': files.map((SnapshotFile f) => f.toMap()).toList(),
    };
  }

  Snapshot copyWith({
    String? deviceName,
    DateTime? timestamp,
    int? totalFiles,
    List<String>? blockHashes,
    SnapshotStatus? status,
    int? logicalBytes,
    int? bytesUploaded,
    List<SnapshotFile>? files,
  }) {
    return Snapshot(
      id: id,
      deviceName: deviceName ?? this.deviceName,
      timestamp: timestamp ?? this.timestamp,
      totalFiles: totalFiles ?? this.totalFiles,
      blockHashes: blockHashes ?? this.blockHashes,
      status: status ?? this.status,
      logicalBytes: logicalBytes ?? this.logicalBytes,
      bytesUploaded: bytesUploaded ?? this.bytesUploaded,
      files: files ?? this.files,
    );
  }

  @override
  bool operator ==(Object other) => other is Snapshot && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'Snapshot($id, $deviceName, ${status.name})';
}

DateTime _readTimestamp(Object? value) {
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value) ?? DateTime.now();
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  return DateTime.now();
}

