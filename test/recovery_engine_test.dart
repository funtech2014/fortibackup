import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fortibackup/models/snapshot_model.dart';
import 'package:fortibackup/services/crypto_service.dart';
import 'package:fortibackup/services/file_saver.dart';
import 'package:fortibackup/services/recovery_service.dart';

void main() {
  group('sanitiseFileName', () {
    test('strips directory components so a restore cannot escape', () {
      expect(sanitiseFileName(r'..\..\Startup\evil.exe'), 'evil.exe');
      expect(sanitiseFileName('C:/Users/ops/report.pdf'), 'report.pdf');
    });

    test('replaces characters Windows rejects', () {
      expect(sanitiseFileName('q1:report*v2?.xlsx'), 'q1_report_v2_.xlsx');
    });

    test('falls back when the name reduces to nothing', () {
      expect(sanitiseFileName('...'), 'restored_file');
      expect(sanitiseFileName('   '), 'restored_file');
    });

    test('truncates to a legal path component length', () {
      expect(sanitiseFileName('a' * 400).length, 255);
    });
  });

  group('RestoreProgress', () {
    test('fraction stays at zero before the block count is known', () {
      const RestoreProgress p = RestoreProgress(
        stage: RestoreStage.fetchingManifest,
      );
      expect(p.fraction, 0.0);
    });

    test('fraction tracks completed blocks and clamps at 1.0', () {
      const RestoreProgress p = RestoreProgress(
        stage: RestoreStage.downloading,
        blocksTotal: 4,
        blocksDone: 3,
      );
      expect(p.fraction, closeTo(0.75, 1e-9));

      const RestoreProgress over = RestoreProgress(
        stage: RestoreStage.downloading,
        blocksTotal: 4,
        blocksDone: 9,
      );
      expect(over.fraction, 1.0);
    });

    test('completion reports full progress regardless of counters', () {
      const RestoreProgress p = RestoreProgress(stage: RestoreStage.complete);
      expect(p.fraction, 1.0);
    });
  });

  group('RestoreResult', () {
    test('formats the RTO as mm:ss.mmm', () {
      const RestoreResult result = RestoreResult(
        snapshotId: 'snap_1',
        files: <RestoredFile>[],
        blocksFetched: 0,
        dedupHits: 0,
        bytesDownloaded: 0,
        duration: Duration(seconds: 74, milliseconds: 812),
      );
      expect(result.rtoLabel, '01:14.812');
    });

    test('sums restored bytes across files', () {
      final RestoreResult result = RestoreResult(
        snapshotId: 'snap_1',
        files: <RestoredFile>[
          RestoredFile(
            relativePath: r'C:\a.txt',
            bytes: Uint8List(10),
            fileName: 'a.txt',
          ),
          RestoredFile(
            relativePath: r'C:\b.txt',
            bytes: Uint8List(32),
            fileName: 'b.txt',
          ),
        ],
        blocksFetched: 2,
        dedupHits: 1,
        bytesDownloaded: 100,
        duration: Duration.zero,
      );
      expect(result.restoredBytes, 42);
    });
  });

  group('restoreSnapshot key handling', () {
    Snapshot buildSnapshot() {
      final String hash = 'a' * 64;
      return Snapshot(
        id: 'snap_1',
        deviceName: 'OPS-WS-01',
        timestamp: DateTime(2026, 1, 1),
        totalFiles: 1,
        blockHashes: <String>[hash],
        files: <SnapshotFile>[
          SnapshotFile(
            relativePath: r'C:\data\ledger.xlsx',
            blockHashes: <String>[hash],
            sizeBytes: 1024,
          ),
        ],
      );
    }

    test('rejects an empty passphrase before touching the network', () async {
      final RecoveryService service = RecoveryService();
      addTearDown(service.dispose);

      expect(
        () => service.restoreSnapshot(
          snapshot: buildSnapshot(),
          secretKey: '   ',
        ),
        throwsA(
          isA<RestoreFailure>().having(
            (RestoreFailure e) => e.isKeyFailure,
            'isKeyFailure',
            isTrue,
          ),
        ),
      );
    });
  });

  group('block re-assembly', () {
    test('concatenated chunks round-trip through encrypt/decrypt', () {
      // Mirrors what the engine does per block: decrypt each chunk, then
      // concatenate in manifest order. Guards the ordering contract without
      // needing Firebase.
      final Uint8List key = CryptoService.deriveKeyBytes('correct horse');
      final List<Uint8List> chunks = <Uint8List>[
        Uint8List.fromList(List<int>.generate(64, (int i) => i)),
        Uint8List.fromList(List<int>.generate(48, (int i) => 200 - i)),
        Uint8List.fromList(List<int>.filled(16, 7)),
      ];

      final List<Uint8List> sealed = chunks
          .map((Uint8List c) => CryptoService.encryptBlockWithKey(c, key))
          .toList();

      final List<Uint8List> plain = sealed
          .map((Uint8List s) => CryptoService.decryptBlockWithKey(s, key))
          .toList();

      final int total = plain.fold(0, (int a, Uint8List b) => a + b.length);
      final Uint8List assembled = Uint8List(total);
      int offset = 0;
      for (final Uint8List part in plain) {
        assembled.setRange(offset, offset + part.length, part);
        offset += part.length;
      }

      final Uint8List expected = Uint8List(total);
      int i = 0;
      for (final Uint8List c in chunks) {
        expected.setRange(i, i + c.length, c);
        i += c.length;
      }

      expect(assembled, equals(expected));
    });

    test('a wrong passphrase fails loudly instead of yielding garbage', () {
      final Uint8List good = CryptoService.deriveKeyBytes('correct horse');
      final Uint8List bad = CryptoService.deriveKeyBytes('battery staple');
      final Uint8List sealed = CryptoService.encryptBlockWithKey(
        Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
        good,
      );

      expect(
        () => CryptoService.decryptBlockWithKey(sealed, bad),
        throwsA(isA<CryptoFailure>()),
      );
    });
  });
}
