import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:sheket/core/models.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';

/// Returns exactly the events handed to it, filtered to the queried range,
/// mirroring how [FakeUsageSource] and [PlatformUsageSource] behave.
class _FixedUsageSource implements UsageSource {
  _FixedUsageSource(this._events);

  final List<ScreenEvent> _events;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> openPermissionSettings() async {}

  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async {
    return _events
        .where((e) => !e.timestamp.isBefore(start) && e.timestamp.isBefore(end))
        .toList();
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late String dbPath;

  setUp(() async {
    dbPath = p.join(await getDatabasesPath(), 'sheket.db');
    if (await File(dbPath).exists()) {
      await File(dbPath).delete();
    }
  });

  tearDown(() async {
    if (await File(dbPath).exists()) {
      await File(dbPath).delete();
    }
  });

  test('a corrected night survives a later sync and a fresh repository instance', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final bedtime = today.subtract(const Duration(days: 1)).add(const Duration(hours: 23));
    final wake = today.add(const Duration(hours: 6));

    final events = [
      ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: bedtime),
      ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: wake),
    ];
    final source = _FixedUsageSource(events);

    final repository = SqfliteNightRepository();

    // (a) seed a detected night.
    await repository.syncFromUsageSource(source, lookbackDays: 1);
    final detected = await repository.latestNight();
    expect(detected, isNotNull);
    expect(detected!.corrected, isFalse);

    // (b) apply a correction, as the night screen's save action does.
    final correctedStart = bedtime.subtract(const Duration(minutes: 15));
    final correctedEnd = wake.add(const Duration(minutes: 10));
    await repository.upsertNight(
      start: correctedStart,
      end: correctedEnd,
      awakenings: 3,
      corrected: true,
    );

    // (c) run a sync again with the same events.
    await repository.syncFromUsageSource(source, lookbackDays: 1);

    // (d) the corrected values must survive the sync.
    final afterSync = await repository.latestNight();
    expect(afterSync, isNotNull);
    expect(afterSync!.corrected, isTrue);
    expect(afterSync.startUtc, correctedStart.toUtc());
    expect(afterSync.endUtc, correctedEnd.toUtc());
    expect(afterSync.awakenings, 3);

    // (e) a fresh repository instance reading the same database must see
    // the same corrected values.
    final freshRepository = SqfliteNightRepository();
    final fromFreshInstance = await freshRepository.latestNight();
    expect(fromFreshInstance, isNotNull);
    expect(fromFreshInstance!.corrected, isTrue);
    expect(fromFreshInstance.startUtc, correctedStart.toUtc());
    expect(fromFreshInstance.endUtc, correctedEnd.toUtc());
    expect(fromFreshInstance.awakenings, 3);
  });
}
