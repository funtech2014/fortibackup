import 'dart:math' as math;
import 'dart:typed_data';

/// Shannon-entropy heuristic used to spot ransomware before it reaches cold
/// storage.
///
/// The agent hashes and scans every block locally. Ordinary documents are
/// highly redundant (English prose sits near 4.5 bits/byte, Office XML near
/// 5-6). Encrypted or compressed data is statistically indistinguishable from
/// random noise and pins near the 8.0 ceiling. A document-shaped file that
/// suddenly reads as noise is the classic signature of bulk encryption.
class EntropyService {
  const EntropyService._();

  /// Maximum entropy for 8-bit symbols: log2(256).
  static const double maxEntropy = 8.0;

  /// Scores at or above this trip quarantine.
  ///
  /// Deliberately conservative: legitimately compressed payloads (zip, jpeg,
  /// mp4) also approach 8.0, so callers that already know a block came from a
  /// compressed container should pass a higher threshold or skip the check.
  static const double anomalyThreshold = 7.5;

  /// Entropy is meaningless on a handful of bytes - a 4-byte block trivially
  /// scores 2.0 - so short blocks are never flagged.
  static const int minimumSampleBytes = 256;

  /// Shannon entropy of [bytes] in bits per byte, 0.0 - 8.0.
  ///
  ///   H(X) = -SUM P(x_i) * log2 P(x_i)
  ///
  /// Runs in O(n) with a fixed 256-slot frequency table, so it is safe to call
  /// on every 4 MB block of a large file.
  static double calculateEntropy(Uint8List bytes) {
    if (bytes.isEmpty) return 0.0;

    // Frequency of each possible byte value.
    final Int32List counts = Int32List(256);
    for (int i = 0; i < bytes.length; i++) {
      counts[bytes[i]]++;
    }

    final double total = bytes.length.toDouble();
    const double ln2 = math.ln2;
    double entropy = 0.0;

    for (int value = 0; value < 256; value++) {
      final int count = counts[value];
      if (count == 0) continue; // 0 * log2(0) is defined as 0.
      final double p = count / total;
      entropy -= p * (math.log(p) / ln2);
    }

    // Guard against floating-point drift pushing us past the ceiling.
    if (entropy < 0.0) return 0.0;
    if (entropy > maxEntropy) return maxEntropy;
    return entropy;
  }

  /// True when [bytes] look encrypted rather than authored.
  ///
  /// Blocks shorter than [minimumSampleBytes] always return false because the
  /// sample is too small for the statistic to mean anything.
  static bool isAnomalous(
    Uint8List bytes, {
    double threshold = anomalyThreshold,
  }) {
    if (bytes.length < minimumSampleBytes) return false;
    return calculateEntropy(bytes) >= threshold;
  }

  /// Convenience wrapper returning both the score and the verdict, so callers
  /// that need to persist the score do not have to scan the block twice.
  static EntropyReading analyse(
    Uint8List bytes, {
    double threshold = anomalyThreshold,
  }) {
    final double score = calculateEntropy(bytes);
    final bool tooShort = bytes.length < minimumSampleBytes;
    return EntropyReading(
      score: score,
      threshold: threshold,
      isAnomalous: !tooShort && score >= threshold,
      sampleBytes: bytes.length,
    );
  }

  /// Human-readable bucket for the console, e.g. "Compressed / encrypted".
  static String classify(double score) {
    if (score >= anomalyThreshold) return 'Compressed / encrypted';
    if (score >= 6.5) return 'Dense binary';
    if (score >= 4.0) return 'Document / text';
    return 'Highly repetitive';
  }
}

/// Result of a single entropy scan.
class EntropyReading {
  const EntropyReading({
    required this.score,
    required this.threshold,
    required this.isAnomalous,
    required this.sampleBytes,
  });

  /// Bits per byte, 0.0 - 8.0.
  final double score;
  final double threshold;
  final bool isAnomalous;
  final int sampleBytes;

  /// How close the block sits to pure randomness, 0.0 - 1.0.
  double get normalized => score / EntropyService.maxEntropy;

  String get classification => EntropyService.classify(score);

  @override
  String toString() =>
      'EntropyReading(${score.toStringAsFixed(3)} bits/byte, '
      'anomalous: $isAnomalous)';
}
