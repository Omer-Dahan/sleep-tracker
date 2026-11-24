import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:sheket/core/error_log.dart';
import 'package:sheket/core/models.dart';
import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/core/sleep_algorithm.dart';
import 'package:sheket/core/sleep_window_preference.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';

import 'support/test_database.dart';

/// Returns exactly the events handed to it, filtered to the queried range,
/// mirroring how [FakeUsageSource] and [PlatformUsageSource] behave.
class _FixedUsageSource implements UsageSource {
  _FixedUsageSource(this._events);

  final List<ScreenEvent> _events;
  final queries = <(DateTime, DateTime)>[];

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> openPermissionSettings() async {}

  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async {
    queries.add((start, end));
    return _events
        .where((e) => !e.timestamp.isBefore(start) && e.timestamp.isBefore(end))
        .toList();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late TestDatabase testDb;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    testDb = await TestDatabase.open('night_repository_test');
  });

  tearDown(() async {
    await testDb.dispose();
  });

  for (final usePreference in [false, true]) {
    test('sync applies the saved sleep bounds when set ($usePreference)', () async {
      final prefs = await SharedPreferences.getInstance();
      if (usePreference) {
        const preference = SleepWindowPreference(
          startMinute: 23 * 60,
          endMinute: 7 * 60,
        );
        expect(await preference.save(prefs), isTrue);
        await prefs.setInt('offset_start_minutes', -20);
        await prefs.setInt('offset_end_minutes', 20);
      }
      final originalStart = DateTime(2026, 1, 1, 20, 30);
      final originalEnd = DateTime(2026, 1, 2, 8);
      final start = DateTime(2026, 1, 1, usePreference ? 23 : 21);
      final end = usePreference ? DateTime(2026, 1, 2, 7) : originalEnd;
      final repository = InMemoryNightRepository();
      await repository.syncFromUsageSource(
        _FixedUsageSource([
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: originalStart,
          ),
          ScreenEvent(
            type: ScreenEventType.screenInteractive,
            timestamp: originalEnd,
          ),
        ]),
        lookbackDays: 1,
        now: DateTime(2026, 1, 2),
      );

      final night = (await repository.latestNight())!;
      expect(night.startUtc, start.toUtc());
      expect(night.endUtc, end.toUtc());
      final segment = (await repository.segmentsForNight(night.id!)).single;
      expect(segment.startUtc.toUtc(), start.toUtc());
      expect(segment.endUtc.toUtc(), end.toUtc());
      if (usePreference) {
        expect(ErrorLog.instance.lines, contains(endsWith(
          'sleep.start.trim original_start=${originalStart.toIso8601String()} '
          'trimmed_start=${start.toIso8601String()} '
          'evidence=none reason=no_usage_after_floor',
        )));
        expect(ErrorLog.instance.lines, contains(endsWith(
          'sleep.end.trim original_end=${originalEnd.toIso8601String()} '
          'trimmed_end=${end.toIso8601String()}',
        )));
      }
    });
  }

  test(
    'scan edges stay at local noon across DST and UTC clock inputs',
    () async {
      for (final day in [DateTime(2026, 3, 27), DateTime(2026, 10, 25)]) {
        final source = _FixedUsageSource([]);
        await InMemoryNightRepository().syncFromUsageSource(
          source,
          lookbackDays: 1,
          now: day.toUtc(),
        );
        final expectedStart = DateTime(day.year, day.month, day.day - 1, 12);
        final expectedEnd = DateTime(day.year, day.month, day.day, 12);
        expect(source.queries.first, (expectedStart, expectedEnd));
        expect(source.queries.last, (
          expectedEnd,
          DateTime(day.year, day.month, day.day + 1, 12),
        ));
        final offsetChange =
            expectedEnd.timeZoneOffset - expectedStart.timeZoneOffset;
        expect(
          expectedEnd.difference(expectedStart),
          const Duration(hours: 24) - offsetChange,
        );
      }
    },
  );

  test(
    'shutdown events and gaps close a synced night at the last screen-on',
    () async {
      final day = DateTime(2026, 1, 2);
      final start = DateTime(2026, 1, 1, 20);
      final trimmedStart = DateTime(2026, 1, 1, 21);
      final firstOn = DateTime(2026, 1, 2, 0);
      final lastOn = firstOn.add(const Duration(minutes: 1));
      for (final shutdown in [true, false]) {
        final events = [
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: start,
          ),
          ScreenEvent(
            type: ScreenEventType.screenInteractive,
            timestamp: firstOn,
          ),
          ScreenEvent(
            type: ScreenEventType.screenInteractive,
            timestamp: lastOn,
          ),
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: lastOn.add(const Duration(minutes: 5)),
          ),
          if (shutdown)
            ScreenEvent.fromWire({
              'type': 'DEVICE_SHUTDOWN',
              'ts': lastOn.add(const Duration(hours: 1)).millisecondsSinceEpoch,
            }),
          ScreenEvent(
            type: ScreenEventType.screenInteractive,
            timestamp: lastOn.add(Duration(hours: shutdown ? 7 : 13)),
          ),
        ];
        // The direct algorithm assertion also covers the long gap crossing a scan edge.
        expect(findSleepWindow(events)!.end, lastOn);
        final repository = InMemoryNightRepository();
        await repository.syncFromUsageSource(
          _FixedUsageSource(events),
          lookbackDays: 1,
          now: day,
        );
        final night = (await repository.latestNight())!;
        expect(night.startUtc, trimmedStart.toUtc());
        expect(night.endUtc, lastOn.toUtc());
        final segments = await repository.segmentsForNight(night.id!);
        expect(segments, hasLength(1));
        expect(segments.single.startUtc.toUtc(), trimmedStart.toUtc());
        expect(segments.single.endUtc.toUtc(), firstOn.toUtc());
      }
    },
  );

  test('two syncs retain the exact detected screen-off segments', () async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day - 1, 23);
    final check = DateTime(now.year, now.month, now.day, 2);
    final off = check.add(const Duration(minutes: 5));
    final end = DateTime(now.year, now.month, now.day, 7);
    final events = [
      ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: start),
      ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: check),
      ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: off),
      ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: end),
    ];
    final detected = findSleepWindow(events)!;
    expect(detected.segments.map((s) => [s.start, s.end]).toList(), [
      [start, check],
      [off, end],
    ]);
    for (final repository in [
      SqfliteNightRepository(),
      InMemoryNightRepository(),
    ]) {
      for (var sync = 0; sync < 2; sync++) {
        await repository.syncFromUsageSource(
          _FixedUsageSource(events),
          lookbackDays: 1,
        );
        final night = (await repository.latestNight())!;
        final stored = await repository.segmentsForNight(night.id!);
        expect(
          stored.map((s) => [s.startUtc.toUtc(), s.endUtc.toUtc()]).toList(),
          detected.segments
              .map((s) => [s.start.toUtc(), s.end.toUtc()])
              .toList(),
        );
        expect(night.awakenings, 1);
      }
    }
  });

  test(
    'a learned shift applies once; a stored night is not re-processed by a later scan',
    () async {
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day - 1, 23);
      final end = DateTime(now.year, now.month, now.day, 6);
      final source = _FixedUsageSource([
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: start,
        ),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: end),
      ]);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('offset_start_minutes', 15);
      final repository = InMemoryNightRepository();
      await repository.syncFromUsageSource(source, lookbackDays: 1);
      final stored = (await repository.latestNight())!;
      expect(stored.startUtc, start.add(const Duration(minutes: 15)).toUtc());

      // A later scan must not touch a day that already has a stored night,
      // even though the offset preference has since changed.
      await prefs.setInt('offset_start_minutes', 600);
      await repository.syncFromUsageSource(source, lookbackDays: 1);
      final unchanged = (await repository.latestNight())!;
      expect(unchanged.startUtc, stored.startUtc);
      expect(unchanged.endUtc, stored.endUtc);
    },
  );

  test(
    'an offset that would invert a brand-new night is guarded instead of stored inverted',
    () async {
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day - 1, 23);
      final end = DateTime(now.year, now.month, now.day, 6);
      final source = _FixedUsageSource([
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: start,
        ),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: end),
      ]);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('offset_start_minutes', 600);
      final repository = InMemoryNightRepository();
      await repository.syncFromUsageSource(source, lookbackDays: 1);
      final guarded = (await repository.latestNight())!;
      expect(guarded.startUtc, start.toUtc());
      expect(guarded.startUtc.isBefore(guarded.endUtc), isTrue);
    },
  );

  test(
    'a candidate night that is mostly motion is rejected and nothing is stored',
    () async {
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day - 1, 23);
      final end = DateTime(now.year, now.month, now.day, 6); // 7h window
      final source = _FixedUsageSource([
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: start,
        ),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: end),
      ]);
      final motionEnd = start.add(const Duration(minutes: 294)); // 70% of 420m
      final sensor = FakeSensorSource([
        SleepSegmentEvent(
          startUtc: start.toUtc(),
          endUtc: motionEnd.toUtc(),
          status: 2,
        ),
        SleepSegmentEvent(
          startUtc: motionEnd.toUtc(),
          endUtc: end.toUtc(),
          status: 1,
        ),
      ])..permissionGranted = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('sensor_corroboration_enabled', true);

      final repository = InMemoryNightRepository();
      await repository.syncFromUsageSource(
        source,
        sensorSource: sensor,
        lookbackDays: 1,
      );

      expect(await repository.latestNight(), isNull);
      expect(
        ErrorLog.instance.lines,
        anyElement(contains('sleep.start.motion_rejected')),
      );

      final night = Night(
        startUtc: start.toUtc(),
        endUtc: end.toUtc(),
        awakenings: 0,
        createdAt: start.toUtc(),
      );
      final corroboration = corroborateNight(night, await sensor.eventsSince(start));
      expect(corroboration.conflict, isTrue);
    },
  );

  test(
    'a candidate night with one short waking segment is still stored, '
    'because the majority was still',
    () async {
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day - 1, 23);
      final end = DateTime(now.year, now.month, now.day, 6); // 7h window
      final source = _FixedUsageSource([
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: start,
        ),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: end),
      ]);
      final motionEnd = start.add(const Duration(minutes: 42)); // 10% of 420m
      final sensor = FakeSensorSource([
        SleepSegmentEvent(
          startUtc: start.toUtc(),
          endUtc: motionEnd.toUtc(),
          status: 2,
        ),
        SleepSegmentEvent(
          startUtc: motionEnd.toUtc(),
          endUtc: end.toUtc(),
          status: 1,
        ),
      ])..permissionGranted = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('sensor_corroboration_enabled', true);

      final repository = InMemoryNightRepository();
      await repository.syncFromUsageSource(
        source,
        sensorSource: sensor,
        lookbackDays: 1,
      );

      final stored = await repository.latestNight();
      expect(stored, isNotNull);
      expect(stored!.startUtc, start.toUtc());
      expect(stored.endUtc, end.toUtc());
    },
  );

  test('night-window filtering uses local hours for UTC events', () {
    final start = DateTime(2026, 1, 2, 20, 1);
    final end = DateTime(2026, 1, 3, 6);
    final window = findSleepWindow([
      ScreenEvent(
        type: ScreenEventType.screenNonInteractive,
        timestamp: start.toUtc(),
      ),
      ScreenEvent(
        type: ScreenEventType.screenInteractive,
        timestamp: end.toUtc(),
      ),
    ]);
    expect(window?.start, DateTime(2026, 1, 2, 21));
  });

  test('UTC inputs use local sleep dates at 23:59, 00:01 and noon', () async {
    final beforeMidnight = DateTime(2026, 1, 2, 23, 59);
    final afterMidnight = DateTime(2026, 1, 3, 0, 1);
    final afterNoon = DateTime(2026, 1, 3, 12, 1);
    expect(sleepDateKey(beforeMidnight.toUtc()), '2026-01-02');
    expect(sleepDateKey(afterMidnight.toUtc()), '2026-01-02');
    expect(sleepDateKey(afterNoon.toUtc()), '2026-01-03');
    for (final repository in [
      SqfliteNightRepository(),
      InMemoryNightRepository(),
    ]) {
      final end = DateTime(2026, 1, 3, 7);
      final first = await repository.upsertNight(
        start: beforeMidnight.toUtc(),
        end: end.toUtc(),
        awakenings: 0,
      );
      final second = await repository.upsertNight(
        start: afterMidnight.toUtc(),
        end: end.toUtc(),
        awakenings: 0,
      );
      expect(second.id, first.id);
      expect(second.startUtc.isUtc, isTrue);
      expect(
        second.startUtc.millisecondsSinceEpoch,
        afterMidnight.millisecondsSinceEpoch,
      );
      expect(await repository.nightsSince(DateTime(2026)), hasLength(1));
    }
  });

  test(
    'correction across midnight updates the original id and survives sync',
    () async {
      for (final repository in [
        SqfliteNightRepository(),
        InMemoryNightRepository(),
      ]) {
        final start = DateTime(2026, 1, 1, 20, 13);
        final end = DateTime(2026, 1, 2, 7);
        final night = await repository.upsertNight(
          start: start,
          end: end,
          awakenings: 0,
        );
        final corrected = await repository.upsertNight(
          nightId: night.id,
          start: DateTime(2026, 1, 2, 0, 48),
          end: end,
          awakenings: 0,
          corrected: true,
        );
        expect(corrected.id, night.id);
        expect(
          (await repository.nightForSleepDate(DateTime(2026, 1, 1, 12)))?.id,
          night.id,
        );
        expect(
          await repository.nightForSleepDate(DateTime(2026, 1, 2, 12)),
          isNull,
        );
        expect(await repository.nightsSince(DateTime(2026)), hasLength(1));
        final after = await repository.upsertNight(
          start: start,
          end: end,
          awakenings: 0,
          overwriteCorrected: false,
        );
        expect(after.corrected, isTrue);
        expect(after.startUtc.toUtc(), corrected.startUtc.toUtc());
      }
    },
  );

  test(
    'version 1 rows migrate to unique sleep dates with segments intact',
    () async {
      final db = await openDatabase(
        testDb.path,
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE nights (id INTEGER PRIMARY KEY, start_utc INTEGER NOT NULL, end_utc INTEGER NOT NULL, awakenings INTEGER NOT NULL, corrected INTEGER NOT NULL, created_at INTEGER NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE segments (id INTEGER PRIMARY KEY, night_id INTEGER, start_utc INTEGER, end_utc INTEGER)',
          );
          for (final hour in [0, 23]) {
            final start = DateTime(2026, 1, 2, hour, 30).millisecondsSinceEpoch;
            final id = await db.insert('nights', {
              'start_utc': start,
              'end_utc': start + 14400000,
              'awakenings': 0,
              'corrected': 0,
              'created_at': start,
            });
            await db.insert('segments', {
              'night_id': id,
              'start_utc': start,
              'end_utc': start + 14400000,
            });
          }
        },
      );
      await db.close();
      final repository = SqfliteNightRepository();
      final nights = await repository.nightsSince(DateTime(2026));
      expect(nights, hasLength(2));
      for (final night in nights) {
        expect(await repository.segmentsForNight(night.id!), hasLength(1));
      }
    },
  );

  test('00:30 and 23:00 starts on one date remain separate nights', () async {
    for (final repository in [
      SqfliteNightRepository(),
      InMemoryNightRepository(),
    ]) {
      final first = await repository.upsertNight(
        start: DateTime(2026, 1, 2, 0, 30),
        end: DateTime(2026, 1, 2, 7),
        awakenings: 0,
      );
      final second = await repository.upsertNight(
        start: DateTime(2026, 1, 2, 23),
        end: DateTime(2026, 1, 3, 7),
        awakenings: 0,
      );
      expect(first.id, isNot(second.id));
      expect(await repository.nightsSince(DateTime(2026)), hasLength(2));
    }
  });

  test(
    'a corrected night survives a later sync and a fresh repository instance',
    () async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final bedtime = today
          .subtract(const Duration(days: 1))
          .add(const Duration(hours: 23));
      final wake = today.add(const Duration(hours: 6));

      final events = [
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: bedtime,
        ),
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
    },
  );

  test(
    'a stored night is not re-processed and stays unchanged after a later scan',
    () async {
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day - 1, 23);
      final end = DateTime(now.year, now.month, now.day, 6);
      final source = _FixedUsageSource([
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: start,
        ),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: end),
      ]);
      for (final repository in [
        SqfliteNightRepository(),
        InMemoryNightRepository(),
      ]) {
        await repository.syncFromUsageSource(source, lookbackDays: 1);
        final stored = (await repository.latestNight())!;
        final queriesBeforeRescan = source.queries.length;

        await repository.syncFromUsageSource(source, lookbackDays: 1);

        // Only the still-empty day gets queried again; the day the stored
        // night belongs to is skipped before the detector ever runs.
        expect(source.queries.length, queriesBeforeRescan + 1);
        expect(
          ErrorLog.instance.lines,
          contains(endsWith('sync.existing_nights_skipped count=1')),
        );
        final afterRescan = (await repository.latestNight())!;
        expect(afterRescan.id, stored.id);
        expect(afterRescan.startUtc, stored.startUtc);
        expect(afterRescan.endUtc, stored.endUtc);
      }
    },
  );

  test(
    'sensor corroboration persists across resync and a fresh repository instance',
    () async {
      for (final repository in [
        SqfliteNightRepository(),
        InMemoryNightRepository(),
      ]) {
        final start = DateTime(2026, 1, 2, 23);
        final end = DateTime(2026, 1, 3, 7);
        final night = await repository.upsertNight(
          start: start,
          end: end,
          awakenings: 0,
        );

        await repository.applyCorroboration(
          night.id!,
          corroborateNight(night, [
            SleepSegmentEvent(
              startUtc: start.toUtc(),
              endUtc: end.toUtc(),
              status: 1,
            ),
            SleepClassifyEvent(
              timestampUtc: start.toUtc().add(const Duration(hours: 2)),
              confidence: 100,
              motion: 0,
              light: 0,
            ),
          ]),
        );

        // A resync of the same night must not wipe out its corroboration.
        await repository.upsertNight(
          start: start,
          end: end,
          awakenings: 0,
          overwriteCorrected: false,
        );

        final reloaded = (await repository.nightsSince(
          DateTime(2026),
        )).single;
        expect(reloaded.sensorSupported, isTrue);
        expect(reloaded.sensorConflict, isFalse);
        expect(reloaded.sensorConfidence, 1.0);
      }
    },
  );

  test('backfill computes and persists corroboration for the last 7 days', () async {
    SharedPreferences.setMockInitialValues({});
    final supportedNightStart = DateTime(2026, 1, 8, 23).toUtc();
    final supportedNightEnd = DateTime(2026, 1, 9, 7).toUtc();
    final noDataNightStart = DateTime(2026, 1, 5, 23).toUtc();
    final noDataNightEnd = DateTime(2026, 1, 6, 7).toUtc();

    final repository = InMemoryNightRepository();
    final supportedNight = await repository.upsertNight(
      start: supportedNightStart,
      end: supportedNightEnd,
      awakenings: 0,
    );
    final noDataNight = await repository.upsertNight(
      start: noDataNightStart,
      end: noDataNightEnd,
      awakenings: 0,
    );

    final source = FakeSensorSource([
      SleepSegmentEvent(
        startUtc: supportedNightStart,
        endUtc: supportedNightEnd,
        status: 1,
      ),
      SleepClassifyEvent(
        timestampUtc: supportedNightStart.add(const Duration(hours: 2)),
        confidence: 100,
        motion: 0,
        light: 0,
      ),
    ]);

    await repository.enableSensorCorroboration(
      source,
      now: DateTime.utc(2026, 1, 10, 12),
    );

    final nights = {
      for (final n in await repository.nightsSince(DateTime.utc(2026, 1, 1)))
        n.id: n,
    };
    expect(nights[supportedNight.id]!.sensorSupported, isTrue);
    expect(nights[noDataNight.id]!.sensorSupported, isFalse);
    expect(nights[noDataNight.id]!.sensorConflict, isFalse);

    // Enabling a second time must not re-run the backfill: a value the
    // backfill itself would never produce from this source must survive.
    await repository.applyCorroboration(
      noDataNight.id!,
      const NightCorroboration(
        supported: true,
        confidence: 1,
        overlapMinutes: 480,
        conflict: false,
      ),
    );
    await repository.enableSensorCorroboration(
      source,
      now: DateTime.utc(2026, 1, 10, 12),
    );
    final after = (await repository.nightsSince(
      DateTime.utc(2026, 1, 1),
    )).firstWhere((n) => n.id == noDataNight.id);
    expect(after.sensorSupported, isTrue);
  });

  group('pruneLocalData', () {
    Future<void> seedSensorEvent(DateTime start) => SheketDatabase.run(
      'seedSensorEvent',
      (db) async {
        await db.execute(
          'CREATE TABLE IF NOT EXISTS sensor_events ('
          'id INTEGER PRIMARY KEY AUTOINCREMENT, event_type TEXT NOT NULL, '
          'start_ms INTEGER NOT NULL, end_ms INTEGER, status INTEGER)',
        );
        await db.insert('sensor_events', {
          'event_type': 'sleep_segment',
          'start_ms': start.millisecondsSinceEpoch,
          'end_ms': start.add(const Duration(hours: 7)).millisecondsSinceEpoch,
          'status': 1,
        });
      },
    );

    Future<List<Object?>> sensorEventStarts() => SheketDatabase.run(
      'sensorEventStarts',
      (db) async {
        final rows = await db.query('sensor_events', orderBy: 'start_ms ASC');
        return rows.map((r) => r['start_ms']).toList();
      },
    );

    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('keeps sensor events within the last 30 days', () async {
      final now = DateTime.utc(2026, 11, 17);
      final recent = now.subtract(const Duration(days: 10));
      await seedSensorEvent(recent);

      await SqfliteNightRepository().pruneLocalData(now: now);

      expect(await sensorEventStarts(), [recent.millisecondsSinceEpoch]);
    });

    test('removes sensor events older than 30 days', () async {
      final now = DateTime.utc(2026, 11, 17);
      await seedSensorEvent(now.subtract(const Duration(days: 40)));

      await SqfliteNightRepository().pruneLocalData(now: now);

      expect(await sensorEventStarts(), isEmpty);
    });

    test('is a no-op when run twice within the same day', () async {
      final now = DateTime.utc(2026, 11, 17);
      final repository = SqfliteNightRepository();

      await seedSensorEvent(now.subtract(const Duration(days: 40)));
      await repository.pruneLocalData(now: now);
      expect(await sensorEventStarts(), isEmpty);

      // A row that would be pruned if the second call actually ran.
      final old = now.subtract(const Duration(days: 40));
      await seedSensorEvent(old);
      await repository.pruneLocalData(now: now.add(const Duration(hours: 1)));

      expect(await sensorEventStarts(), [old.millisecondsSinceEpoch]);
    });

    test('deletes segments whose night no longer exists', () async {
      final repository = SqfliteNightRepository();
      final night = await repository.upsertNight(
        start: DateTime.utc(2026, 1, 2, 23),
        end: DateTime.utc(2026, 1, 3, 7),
        awakenings: 0,
        segments: [
          NightSegment(
            startUtc: DateTime.utc(2026, 1, 2, 23),
            endUtc: DateTime.utc(2026, 1, 3, 1),
          ),
        ],
      );

      final db = await SheketDatabase.open();
      await db.delete('nights', where: 'id = ?', whereArgs: [night.id]);
      expect(await repository.segmentsForNight(night.id!), isNotEmpty);

      await repository.pruneLocalData(now: DateTime.utc(2026, 11, 17));

      expect(await repository.segmentsForNight(night.id!), isEmpty);
    });
  });
}
