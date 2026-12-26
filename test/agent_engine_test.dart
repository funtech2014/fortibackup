import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:fortibackup/models/snapshot_model.dart';
import 'package:fortibackup/services/agent_scheduler_service.dart';
import 'package:fortibackup/services/block_splitter_service.dart';
import 'package:fortibackup/services/crypto_service.dart';
import 'package:fortibackup/services/entropy_service.dart';

/// A block of a single repeated byte: zero entropy.
Uint8List _uniform(int length, [int value = 0x41]) =>
    Uint8List(length)..fillRange(0, length, value);

/// Pseudo-random bytes, standing in for ransomware-encrypted content. A seeded
/// generator keeps the test deterministic.
Uint8List _random(int length, [int seed = 7]) {
  final Random rnd = Random(seed);
  final Uint8List out = Uint8List(length);
  for (int i = 0; i < length; i++) {
    out[i] = rnd.nextInt(256);
  }
  return out;
}

/// Prose-like content, the shape of a normal document.
Uint8List _prose(int length) {
  const String sample =
      'The quarterly report covers revenue, headcount and the '
      'remediation plan agreed with the security team. ';
  final StringBuffer buffer = StringBuffer();
  while (buffer.length < length) {
    buffer.write(sample);
  }
  return Uint8List.fromList(
    utf8.encode(buffer.toString().substring(0, length)),
  );
}

void main() {
  group('EntropyService', () {
    test('uniform data has zero entropy', () {
      expect(EntropyService.calculateEntropy(_uniform(4096)), 0.0);
    });

    test('empty input is defined as zero', () {
      expect(EntropyService.calculateEntropy(Uint8List(0)), 0.0);
    });

    test('every byte value used equally yields the 8.0 ceiling', () {
      // One occurrence of each of the 256 values: H = log2(256) = 8.
      final Uint8List all = Uint8List.fromList(
        List<int>.generate(256, (int i) => i),
      );
      expect(EntropyService.calculateEntropy(all), closeTo(8.0, 1e-9));
    });

    test('a two-symbol 50/50 split yields exactly 1 bit', () {
      final Uint8List coin = Uint8List.fromList(
        List<int>.generate(1000, (int i) => i.isEven ? 0 : 1),
      );
      expect(EntropyService.calculateEntropy(coin), closeTo(1.0, 1e-9));
    });

    test('scores never leave the 0-8 range', () {
      for (final Uint8List sample in <Uint8List>[
        _uniform(1024),
        _prose(4096),
        _random(4096),
      ]) {
        final double h = EntropyService.calculateEntropy(sample);
        expect(h, greaterThanOrEqualTo(0.0));
        expect(h, lessThanOrEqualTo(EntropyService.maxEntropy));
      }
    });

    test('random data trips the heuristic, prose does not', () {
      expect(EntropyService.isAnomalous(_random(64 * 1024)), isTrue);
      expect(EntropyService.isAnomalous(_prose(64 * 1024)), isFalse);
    });

    test('short samples are never flagged', () {
      // 64 random bytes would score high, but the sample is too small to mean
      // anything, so it must not raise an alert.
      expect(EntropyService.isAnomalous(_random(64)), isFalse);
    });

    test('analyse reports score, verdict and classification together', () {
      final EntropyReading reading = EntropyService.analyse(_random(32 * 1024));
      expect(reading.isAnomalous, isTrue);
      expect(reading.score, greaterThan(EntropyService.anomalyThreshold));
      expect(reading.normalized, closeTo(reading.score / 8.0, 1e-9));
      expect(reading.classification, 'Compressed / encrypted');
    });
  });

  group('CryptoService', () {
    const String passphrase = 'correct horse battery staple';

    test('computeSha256 matches the known digest of an empty input', () {
      expect(
        CryptoService.computeSha256(Uint8List(0)),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
    });

    test('hashing is stable and content-addressed', () {
      final Uint8List a = _prose(8192);
      final Uint8List b = _prose(8192);
      expect(CryptoService.computeSha256(a), CryptoService.computeSha256(b));
      expect(
        CryptoService.computeSha256(a),
        isNot(CryptoService.computeSha256(_prose(8193))),
      );
    });

    test('encrypt/decrypt round-trips', () async {
      final Uint8List plain = _prose(20000);
      final Uint8List sealed = await CryptoService.encryptBlock(
        plain,
        passphrase,
      );
      final Uint8List opened = await CryptoService.decryptBlock(
        sealed,
        passphrase,
      );
      expect(opened, equals(plain));
    });

    test('output is IV + ciphertext + tag, and is not the plaintext', () async {
      final Uint8List plain = _prose(4096);
      final Uint8List sealed = await CryptoService.encryptBlock(
        plain,
        passphrase,
      );
      expect(
        sealed.length,
        plain.length +
            CryptoService.ivLengthBytes +
            CryptoService.macLengthBytes,
      );
      expect(sealed.sublist(0, 64), isNot(equals(plain.sublist(0, 64))));
    });

    test(
      'a fresh IV per call means identical input seals differently',
      () async {
        final Uint8List plain = _prose(2048);
        final Uint8List first = await CryptoService.encryptBlock(
          plain,
          passphrase,
        );
        final Uint8List second = await CryptoService.encryptBlock(
          plain,
          passphrase,
        );
        expect(first, isNot(equals(second)));
        // Both must still open to the same plaintext.
        expect(
          await CryptoService.decryptBlock(second, passphrase),
          equals(plain),
        );
      },
    );

    test('the wrong passphrase fails authentication', () async {
      final Uint8List sealed = await CryptoService.encryptBlock(
        _prose(2048),
        passphrase,
      );
      expect(
        () => CryptoService.decryptBlock(sealed, 'not the passphrase'),
        throwsA(isA<CryptoFailure>()),
      );
    });

    test('tampered ciphertext is rejected by the GCM tag', () async {
      final Uint8List sealed = await CryptoService.encryptBlock(
        _prose(2048),
        passphrase,
      );
      // Flip a bit well past the IV.
      sealed[40] = sealed[40] ^ 0xFF;
      expect(
        () => CryptoService.decryptBlock(sealed, passphrase),
        throwsA(isA<CryptoFailure>()),
      );
    });

    test('a truncated buffer is rejected before decryption', () {
      expect(
        () => CryptoService.decryptBlockWithKey(
          Uint8List(8),
          CryptoService.deriveKeyBytes(passphrase),
        ),
        throwsA(isA<CryptoFailure>()),
      );
    });

    test('key derivation is deterministic and 32 bytes', () {
      final Uint8List a = CryptoService.deriveKeyBytes(passphrase);
      final Uint8List b = CryptoService.deriveKeyBytes(passphrase);
      expect(a.length, CryptoService.keyLengthBytes);
      expect(a, equals(b));
      expect(a, isNot(equals(CryptoService.deriveKeyBytes('other'))));
    });

    test('a short key is refused', () {
      expect(
        () => CryptoService.encryptBlockWithKey(_prose(64), Uint8List(16)),
        throwsA(isA<CryptoFailure>()),
      );
    });

    test('selfTest passes for any usable passphrase', () {
      expect(CryptoService.selfTest(passphrase), isTrue);
    });
  });

  group('BlockSplitterService', () {
    late Directory tmp;
    late BlockSplitterService splitter;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('fortibackup_test_');
      // Firebase is absent under `flutter test`, so the service degrades to
      // local processing - exactly the path we want to exercise here.
      splitter = BlockSplitterService(blockSize: 4096);
    });

    tearDown(() async {
      splitter.dispose();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {
        // Windows occasionally holds the handle a moment longer.
      }
    });

    test('splits a file into ceil(size / blockSize) blocks', () async {
      final File file = File('${tmp.path}/report.txt');
      // 10000 bytes at 4096 per block = 3 blocks.
      await file.writeAsBytes(_prose(10000));

      final FileBackupReport report = await splitter.processFile(
        file,
        secretKey: 'pass',
      );

      expect(report.skipped, isFalse);
      expect(report.halted, isFalse);
      expect(report.blocks.length, 3);
      expect(report.logicalBytes, 10000);
      expect(report.blockHashes.length, 3);
    });

    test('block hashes match a direct SHA-256 of the same chunks', () async {
      final Uint8List content = _prose(9000);
      final File file = File('${tmp.path}/hashme.txt');
      await file.writeAsBytes(content);

      final FileBackupReport report = await splitter.processFile(
        file,
        secretKey: 'pass',
      );

      expect(
        report.blocks.first.hash,
        CryptoService.computeSha256(Uint8List.sublistView(content, 0, 4096)),
      );
    });

    test('a high-entropy file is quarantined and halts processing', () async {
      final File file = File('${tmp.path}/invoices.pdf.locked');
      // Three blocks worth of random bytes: the first must trip the heuristic
      // and stop the run before the rest are touched.
      await file.writeAsBytes(_random(12288));

      final FileBackupReport report = await splitter.processFile(
        file,
        secretKey: 'pass',
      );

      expect(report.halted, isTrue);
      expect(report.blocks.length, 1, reason: 'processing must stop at once');
      expect(report.blocks.single.outcome, BlockOutcome.quarantined);
      expect(
        report.blocks.single.entropy,
        greaterThan(EntropyService.anomalyThreshold),
      );
      expect(report.uploadedBytes, 0, reason: 'nothing may be committed');
    });

    test('identical blocks inside one run are deduplicated', () async {
      // Two identical 4096-byte halves produce the same hash; the second is a
      // cache hit and must not be uploaded again.
      final Uint8List half = _prose(4096);
      final Uint8List doubled = Uint8List(8192)
        ..setRange(0, 4096, half)
        ..setRange(4096, 8192, half);

      final File file = File('${tmp.path}/repeated.txt');
      await file.writeAsBytes(doubled);

      final FileBackupReport report = await splitter.processFile(
        file,
        secretKey: 'pass',
      );

      expect(report.blocks.length, 2);
      expect(report.blocks[0].hash, report.blocks[1].hash);
      expect(report.blocks[1].outcome, BlockOutcome.deduplicated);
      expect(report.dedupHits, 1);
    });

    test('a missing file is reported, not thrown', () async {
      final FileBackupReport report = await splitter.processFile(
        File('${tmp.path}/does_not_exist.txt'),
        secretKey: 'pass',
      );

      expect(report.skipped, isTrue);
      expect(report.error, isNotNull);
      expect(report.blocks, isEmpty);
    });

    test('an empty file yields no blocks', () async {
      final File file = File('${tmp.path}/empty.txt');
      await file.writeAsBytes(<int>[]);

      final FileBackupReport report = await splitter.processFile(
        file,
        secretKey: 'pass',
      );

      expect(report.blocks, isEmpty);
      expect(report.halted, isFalse);
    });

    test('progress is emitted per block', () async {
      final File file = File('${tmp.path}/progress.txt');
      await file.writeAsBytes(_prose(10000));

      final List<BlockResult> seen = <BlockResult>[];
      await splitter.processFile(file, secretKey: 'pass', onBlock: seen.add);

      expect(seen.length, 3);
      expect(seen.map((BlockResult b) => b.index), <int>[0, 1, 2]);
    });
  });

  group('AgentSchedulerService manifest', () {
    late Directory root;

    setUp(() async {
      // Deliberately NOT Directory.systemTemp: on Windows that resolves under
      // AppData\Local\Temp, which `_isIgnored` excludes by design, so every
      // fixture file would be skipped and the run would find nothing.
      root = await Directory.current.createTemp('forti_manifest_');
    });

    tearDown(() async {
      if (root.existsSync()) await root.delete(recursive: true);
    });

    /// The per-file manifest was silently never written: `_recordSnapshot`
    /// built its Snapshot without `files:`, so every snapshot stored `[]` and
    /// `hasFileManifest` was always false. Restores quietly fell back to
    /// grouping blocks by source path. Nothing failed loudly, which is exactly
    /// why it survived - so this asserts on the manifest directly.
    test(
      'a run records one manifest entry per file, with relative paths',
      () async {
        final Directory nested = Directory(
          '${root.path}${Platform.pathSeparator}reports',
        )..createSync(recursive: true);
        File(
          '${root.path}${Platform.pathSeparator}notes.txt',
        ).writeAsBytesSync(_prose(9000));
        File(
          '${nested.path}${Platform.pathSeparator}q3.txt',
        ).writeAsBytesSync(_prose(5000));

        final AgentSchedulerService scheduler = AgentSchedulerService(
          deviceName: 'TEST-PC',
        );
        addTearDown(scheduler.dispose);
        scheduler.secretKey = 'a-perfectly-fine-passphrase';
        await scheduler.setTargetDirectory(root.path);

        final BackupRunResult? result = await scheduler.startBackupNow();

        expect(result, isNotNull);
        expect(result!.files, hasLength(2));

        final List<String> paths =
            result.files.map((SnapshotFile f) => f.relativePath).toList()
              ..sort();
        expect(paths, <String>['notes.txt', 'reports/q3.txt']);

        // Every block in the flat list must be accounted for by exactly one
        // file, otherwise re-assembly would drop or duplicate content.
        final int fromManifest = result.files.fold(
          0,
          (int sum, SnapshotFile f) => sum + f.blockHashes.length,
        );
        expect(fromManifest, result.blockHashes.length);

        for (final SnapshotFile f in result.files) {
          expect(f.blockHashes, isNotEmpty);
          expect(f.sizeBytes, greaterThan(0));
          expect(f.relativePath, isNot(contains(r'\')));
          expect(f.relativePath, isNot(startsWith('/')));
        }
      },
    );

    test('a suspicious file is isolated without costing the others their '
        'backup', () async {
      String at(String name) => '${root.path}${Platform.pathSeparator}$name';

      // Named so it sorts first: if quarantine still aborted the loop, the
      // clean files that follow would be the ones silently lost.
      File(at('a_ransom.locked')).writeAsBytesSync(_random(80000));
      File(at('b_report.txt')).writeAsBytesSync(_prose(4000));
      File(at('c_notes.txt')).writeAsBytesSync(_prose(3000));

      final AgentSchedulerService scheduler = AgentSchedulerService(
        deviceName: 'TEST-PC',
      );
      addTearDown(scheduler.dispose);
      scheduler.secretKey = 'a-perfectly-fine-passphrase';
      await scheduler.setTargetDirectory(root.path);

      final BackupRunResult? result = await scheduler.startBackupNow();

      expect(result, isNotNull);
      expect(result!.quarantinedPaths, hasLength(1));
      expect(result.quarantinedPaths.single, contains('a_ransom.locked'));
      expect(result.status, SnapshotStatus.flagged);

      // The two clean files still got backed up.
      expect(result.filesProcessed, 2);
      final List<String> protected =
          result.files.map((SnapshotFile f) => f.relativePath).toList()..sort();
      expect(protected, <String>['b_report.txt', 'c_notes.txt']);

      // The quarantined file is deliberately absent from the manifest: it was
      // never uploaded, so a restore must not try to re-assemble it.
      expect(
        result.files.any(
          (SnapshotFile f) => f.relativePath.contains('a_ransom'),
        ),
        isFalse,
      );
    });

    test('a second run reports files added, changed and removed', () async {
      String at(String name) => '${root.path}${Platform.pathSeparator}$name';

      File(at('keep.txt')).writeAsBytesSync(_prose(4000));
      File(at('gone.txt')).writeAsBytesSync(_prose(3000));
      File(at('edited.txt')).writeAsBytesSync(_prose(3500));

      final AgentSchedulerService scheduler = AgentSchedulerService(
        deviceName: 'TEST-PC',
      );
      addTearDown(scheduler.dispose);
      scheduler.secretKey = 'a-perfectly-fine-passphrase';
      await scheduler.setTargetDirectory(root.path);

      final BackupRunResult? first = await scheduler.startBackupNow();
      expect(first, isNotNull);
      // Nothing to compare a first run against.
      expect(first!.hasChanges, isFalse);

      File(at('gone.txt')).deleteSync();
      File(at('edited.txt')).writeAsBytesSync(_prose(6000));
      File(at('fresh.txt')).writeAsBytesSync(_prose(2500));

      final BackupRunResult? second = await scheduler.startBackupNow();

      expect(second, isNotNull);
      expect(second!.addedPaths, <String>['fresh.txt']);
      expect(second.removedPaths, <String>['gone.txt']);
      expect(second.modifiedPaths, <String>['edited.txt']);
      expect(second.hasChanges, isTrue);
    });
  });
}
