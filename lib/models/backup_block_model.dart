import 'package:crypto/crypto.dart';

/// A single content-addressed chunk of a backed-up file.
///
/// FortiBackup splits every file into blocks and stores each unique
/// [fileHash] exactly once, which is what makes deduplication possible.
class BackupBlock {
  const BackupBlock({
    required this.id,
    required this.fileHash,
    required this.sizeBytes,
    required this.createdAt,
    this.isQuarantined = false,
    this.entropyScore = 0.0,
    this.sourcePath = '',
    this.deviceName = '',
    this.refCount = 0,
  });

  /// Supabase row id (the block's SHA-256 hash).
  final String id;

  /// Hex encoded SHA-256 digest of the block contents (64 characters).
  final String fileHash;

  final int sizeBytes;

  /// Set when the block tripped the ransomware heuristic and was never
  /// committed to cold storage.
  final bool isQuarantined;

  /// Shannon entropy of the block, in bits per byte (0.0 - 8.0).
  ///
  /// Ordinary documents land around 4-6. Anything approaching 8.0 is
  /// indistinguishable from random noise, i.e. compressed or encrypted.
  final double entropyScore;

  final DateTime createdAt;

  /// Absolute path the block was read from on the agent machine.
  final String sourcePath;

  final String deviceName;

  /// How many snapshots reference this block's ciphertext. Zero means
  /// nothing was ever actually uploaded - true for every quarantined block,
  /// and briefly true for a block an operator just released from quarantine
  /// (the agent hasn't re-scanned and re-uploaded it yet).
  final int refCount;

  /// Entropy at or above this value trips quarantine.
  static const double entropyThreshold = 7.8;

  /// True when the block's randomness is high enough to suspect that
  /// ransomware encrypted the source file before the agent read it.
  bool get looksEncrypted => entropyScore >= entropyThreshold;

  /// True when this block's ciphertext actually exists in cold storage and
  /// can be downloaded - as opposed to merely being *referenced* by a
  /// snapshot's manifest, which quarantined blocks also are.
  bool get isRestorable => !isQuarantined && refCount > 0;

  /// Short form of the hash for dense table cells.
  String get shortHash =>
      fileHash.length <= 12 ? fileHash : '${fileHash.substring(0, 12)}…';

  String get readableSize => formatBytes(sizeBytes);

  /// Computes the SHA-256 digest used as a block's content address.
  static String hashOf(List<int> bytes) => sha256.convert(bytes).toString();

  factory BackupBlock.fromMap(String id, Map<String, dynamic> map) {
    return BackupBlock(
      id: id,
      fileHash: (map['file_hash'] as String?) ?? '',
      sizeBytes: (map['size_bytes'] as num?)?.toInt() ?? 0,
      isQuarantined: (map['is_quarantined'] as bool?) ?? false,
      entropyScore: (map['entropy_score'] as num?)?.toDouble() ?? 0.0,
      createdAt: _readTimestamp(map['created_at']),
      sourcePath: (map['source_path'] as String?) ?? '',
      deviceName: (map['device_name'] as String?) ?? '',
      refCount: (map['ref_count'] as num?)?.toInt() ?? 0,
    );
  }

  /// Builds from a Supabase/Postgrest row, which already carries `id`.
  factory BackupBlock.fromRow(Map<String, dynamic> row) =>
      BackupBlock.fromMap((row['id'] as String?) ?? '', row);

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'file_hash': fileHash,
      'size_bytes': sizeBytes,
      'is_quarantined': isQuarantined,
      'entropy_score': entropyScore,
      'created_at': createdAt.toUtc().toIso8601String(),
      'source_path': sourcePath,
      'device_name': deviceName,
    };
  }

  BackupBlock copyWith({
    String? fileHash,
    int? sizeBytes,
    bool? isQuarantined,
    double? entropyScore,
    DateTime? createdAt,
    String? sourcePath,
    String? deviceName,
    int? refCount,
  }) {
    return BackupBlock(
      id: id,
      fileHash: fileHash ?? this.fileHash,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      isQuarantined: isQuarantined ?? this.isQuarantined,
      entropyScore: entropyScore ?? this.entropyScore,
      createdAt: createdAt ?? this.createdAt,
      sourcePath: sourcePath ?? this.sourcePath,
      deviceName: deviceName ?? this.deviceName,
      refCount: refCount ?? this.refCount,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BackupBlock && other.id == id && other.fileHash == fileHash;

  @override
  int get hashCode => Object.hash(id, fileHash);

  @override
  String toString() => 'BackupBlock($id, $shortHash, $readableSize)';
}

DateTime _readTimestamp(Object? value) {
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value) ?? DateTime.now();
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  return DateTime.now();
}

/// Renders a byte count using binary units (KiB steps, decimal-ish labels).
String formatBytes(num bytes, {int decimals = 1}) {
  const List<String> units = <String>['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
  if (bytes <= 0) return '0 B';
  double value = bytes.toDouble();
  int unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : decimals)} ${units[unit]}';
}

