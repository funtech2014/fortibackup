import 'package:flutter_test/flutter_test.dart';

import 'package:fortibackup/models/backup_block_model.dart';
import 'package:fortibackup/models/snapshot_model.dart';
import 'package:fortibackup/providers/dashboard_provider.dart';

/// Local test fixtures - not shipped in the app, just enough shape to
/// exercise DashboardProvider's metric calculations without a live backend.
/// Hash A is referenced twice across the two snapshots so the dedup maths has
/// something real to save.
final BackupBlock _blockA = BackupBlock(
  id: 'blk_a',
  fileHash: 'aaaa',
  sizeBytes: 1000,
  entropyScore: 4.5,
  createdAt: DateTime.now(),
  deviceName: 'DEV-A',
);
final BackupBlock _blockB = BackupBlock(
  id: 'blk_b',
  fileHash: 'bbbb',
  sizeBytes: 2000,
  entropyScore: 5.0,
  createdAt: DateTime.now(),
  deviceName: 'DEV-B',
);
final BackupBlock _blockC = BackupBlock(
  id: 'blk_c',
  fileHash: 'cccc',
  sizeBytes: 3000,
  isQuarantined: true,
  entropyScore: 7.9,
  createdAt: DateTime.now(),
  deviceName: 'DEV-B',
);

final List<BackupBlock> _fixtureBlocks = <BackupBlock>[
  _blockA,
  _blockB,
  _blockC,
];

final List<Snapshot> _fixtureSnapshots = <Snapshot>[
  Snapshot(
    id: 'snap_1',
    deviceName: 'DEV-A',
    timestamp: DateTime.now(),
    totalFiles: 10,
    blockHashes: <String>['aaaa', 'bbbb', 'aaaa'],
  ),
  Snapshot(
    id: 'snap_2',
    deviceName: 'DEV-B',
    timestamp: DateTime.now(),
    totalFiles: 5,
    status: SnapshotStatus.flagged,
    blockHashes: <String>['bbbb', 'cccc'],
  ),
];

void main() {
  group('DashboardProvider metrics', () {
    late DashboardProvider provider;

    setUp(() {
      // autoStart: false keeps Supabase out of the unit test; debugSeed feeds
      // the fixtures above directly.
      provider = DashboardProvider(autoStart: false)
        ..debugSeed(_fixtureSnapshots, _fixtureBlocks);
    });

    tearDown(() => provider.dispose());

    test('formatBytes renders binary units', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
    });

    test('snapshot status round-trips through its name', () {
      expect(SnapshotStatus.fromName('flagged'), SnapshotStatus.flagged);
      expect(SnapshotStatus.fromName('restoring'), SnapshotStatus.restoring);
      // Unknown values fall back to success rather than throwing.
      expect(SnapshotStatus.fromName('bogus'), SnapshotStatus.success);
    });

    test('quarantined blocks are excluded from stored bytes', () {
      expect(_blockA.looksEncrypted, isFalse);
      expect(_blockC.looksEncrypted, isTrue);
      expect(
        _blockC.entropyScore,
        greaterThanOrEqualTo(BackupBlock.entropyThreshold),
      );
      expect(provider.totalBackedUpBytes, _blockA.sizeBytes + _blockB.sizeBytes);
    });

    test('dedup savings stay within 0-100%', () {
      final double pct = provider.dedupSavingsPercent;
      expect(pct, greaterThan(0));
      expect(pct, lessThanOrEqualTo(100));
      expect(provider.dedupSavingsFraction, closeTo(pct / 100, 0.0001));
    });

    test('active alerts count reflects only currently-quarantined blocks', () {
      // Not "+ flagged snapshots" - a snapshot's stored status freezes at
      // backup time and never reverts, so adding it in would double-count
      // the same incident and never reach zero even after every block
      // behind it is resolved. See effectiveStatus below for the same fix
      // applied to how a snapshot's own badge is displayed.
      expect(provider.activeAlertsCount, provider.quarantinedBlocks.length);
      expect(provider.activeAlertsCount, greaterThan(0));
    });

    test('effectiveStatus clears once every block it flagged is resolved', () {
      // snap_2 is stored as flagged (cccc is still quarantined).
      expect(provider.effectiveStatus(_fixtureSnapshots[1]), SnapshotStatus.flagged);

      // Resolve the block outside the snapshot's control (Allow or Delete
      // both clear is_quarantined / remove the row) and re-seed - the
      // snapshot's *stored* status is still 'flagged' in this fixture, but
      // effectiveStatus must stop reporting a live threat.
      final BackupBlock resolvedC = _blockC.copyWith(isQuarantined: false);
      provider.debugSeed(_fixtureSnapshots, <BackupBlock>[
        _blockA,
        _blockB,
        resolvedC,
      ]);
      expect(provider.effectiveStatus(_fixtureSnapshots[1]), SnapshotStatus.success);
    });

    test(
      'effectiveStatus only flags the newest snapshot sharing an '
      'unresolved hash',
      () {
        // Same still-quarantined file (cccc) re-detected across three
        // separate runs, newest first - mirrors a file that never gets
        // removed from the watch folder and so gets re-flagged on every
        // scheduled cycle. Only snap_new (the most recent) should badge.
        final Snapshot snapNew = Snapshot(
          id: 'snap_new',
          deviceName: 'DEV-B',
          timestamp: DateTime.now(),
          totalFiles: 2,
          status: SnapshotStatus.flagged,
          blockHashes: <String>['bbbb', 'cccc'],
        );
        final Snapshot snapMid = Snapshot(
          id: 'snap_mid',
          deviceName: 'DEV-B',
          timestamp: DateTime.now().subtract(const Duration(hours: 1)),
          totalFiles: 2,
          status: SnapshotStatus.flagged,
          blockHashes: <String>['bbbb', 'cccc'],
        );
        final Snapshot snapOld = Snapshot(
          id: 'snap_old',
          deviceName: 'DEV-B',
          timestamp: DateTime.now().subtract(const Duration(hours: 2)),
          totalFiles: 2,
          status: SnapshotStatus.flagged,
          blockHashes: <String>['bbbb', 'cccc'],
        );

        // Provider streams newest-first, same as the real Supabase query.
        provider.debugSeed(<Snapshot>[
          snapNew,
          snapMid,
          snapOld,
        ], _fixtureBlocks);

        expect(provider.effectiveStatus(snapNew), SnapshotStatus.flagged);
        expect(provider.effectiveStatus(snapMid), SnapshotStatus.success);
        expect(provider.effectiveStatus(snapOld), SnapshotStatus.success);
      },
    );

    test('devices are unique and sorted', () {
      final List<String> devices = provider.devices;
      expect(devices.toSet().length, devices.length);
      final List<String> sorted = List<String>.from(devices)..sort();
      expect(devices, sorted);
    });
  });
}
