import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:sheket/core/nap.dart';
import 'package:sheket/data/night_repository.dart';

/// An in-memory [PurgeMarker] so each test gets its own, instead of sharing
/// the real `SharedPreferences` singleton with every other test in the file.
class FakePurgeMarker implements PurgeMarker {
  bool _written = false;

  @override
  Future<bool> read() async => _written;

  @override
  Future<void> write() async => _written = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late String dbPath;

  setUp(() async {
    dbPath = p.join(await getDatabasesPath(), 'sheket.db');
    if (await File(dbPath).exists()) await File(dbPath).delete();
    SheketDatabase.forget();
  });

  tearDown(() async {
    await (await SheketDatabase.open()).close();
    SheketDatabase.forget();
    if (await File(dbPath).exists()) await File(dbPath).delete();
  });

  final start = DateTime.utc(2026, 11, 20, 14);
  final ringAt = start.add(const Duration(minutes: 20));

  test('a started nap keeps its row after reopening', () async {
    final repository = SqfliteNapRepository();
    final nap = await repository.startNap(
      start: start,
      plannedMinutes: 20,
      ringAt: ringAt,
      presetName: 'power nap',
    );

    expect(nap.id, isNotNull);
    expect(nap.isRunning, isTrue);
    expect(nap.sleepDate, sleepDateKey(start));

    await (await SheketDatabase.open()).close();
    SheketDatabase.forget();

    final reopened = SqfliteNapRepository();
    final running = await reopened.runningNap();
    expect(running, isNotNull);
    expect(running!.id, nap.id);
    expect(running.plannedMinutes, 20);
    expect(running.presetName, 'power nap');
    expect(running.ringUtc, ringAt.toUtc());
  });

  test('a stale running nap is closed with the ring time, not dropped', () async {
    final repository = SqfliteNapRepository();
    final nap = await repository.startNap(
      start: start,
      plannedMinutes: 20,
      ringAt: ringAt,
    );

    final stillFresh = await repository.pendingNapThatDied(
      now: ringAt.add(const Duration(minutes: 29)),
    );
    expect(stillFresh, isEmpty);
    expect((await repository.runningNap())!.id, nap.id);

    final died = await repository.pendingNapThatDied(
      now: ringAt.add(const Duration(minutes: 31)),
    );
    expect(died, hasLength(1));
    expect(died.single.id, nap.id);
    expect(died.single.wasCompleted, isTrue);
    expect(died.single.endedUtc, ringAt.toUtc());

    expect(await repository.runningNap(), isNull);
    final naps = await repository.napsOn(start);
    expect(naps.single.wasCompleted, isTrue);
    expect(naps.single.endedUtc, ringAt.toUtc());
  });

  test('cancelling keeps the row with cancelled', () async {
    final repository = SqfliteNapRepository();
    final nap = await repository.startNap(
      start: start,
      plannedMinutes: 20,
      ringAt: ringAt,
    );
    final endedAt = start.add(const Duration(minutes: 5));

    final cancelled = await repository.cancelNap(nap.id!, endedAt);

    expect(cancelled.status, NapStatus.cancelled);
    expect(cancelled.wasCompleted, isFalse);
    expect(cancelled.isRunning, isFalse);
    expect(cancelled.endedUtc, endedAt.toUtc());

    final recent = await repository.recentNaps();
    expect(recent.single.status, NapStatus.cancelled);
  });

  test('night sync over the same day does not touch naps', () async {
    final naps = SqfliteNapRepository();
    final nights = SqfliteNightRepository();

    await naps.startNap(start: start, plannedMinutes: 20, ringAt: ringAt);
    await nights.upsertNight(
      start: start,
      end: start.add(const Duration(hours: 8)),
      awakenings: 0,
    );

    final napsAfterSync = await naps.napsOn(start);
    expect(napsAfterSync, hasLength(1));
    expect((await naps.runningNap())!.sleepDate, sleepDateKey(start));
    expect(await nights.latestNight(), isNotNull);
  });

  test('purging on the shared handle does not stop a nap starting and reading after', () async {
    final nights = SqfliteNightRepository();
    final naps = SqfliteNapRepository();

    await SheketDatabase.open();
    await nights.purgeMiddayNights(marker: FakePurgeMarker());

    final nap = await naps.startNap(start: start, plannedMinutes: 20, ringAt: ringAt);
    final running = await naps.runningNap();

    expect(running, isNotNull);
    expect(running!.id, nap.id);
    expect(running.plannedMinutes, 20);
  });
}
