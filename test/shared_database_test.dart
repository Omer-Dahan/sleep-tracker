import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:sheket/core/error_log.dart';
import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/data/night_csv.dart';
import 'package:sheket/data/night_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  final openWithSchema = SheketDatabase.opener;
  late String dbPath;
  late Directory logDir;
  late ErrorLog previousLog;
  late int opens;

  List<String> reopenLines() => ErrorLog.instance.lines.where((line) => line.contains('db.reopen')).toList();

  setUp(() async {
    dbPath = p.join(await getDatabasesPath(), 'sheket.db');
    if (await File(dbPath).exists()) await File(dbPath).delete();
    SheketDatabase.forget();
    opens = 0;
    SheketDatabase.opener = () {
      opens++;
      return openWithSchema();
    };
    logDir = await Directory.systemTemp.createTemp('shared_database_test');
    previousLog = ErrorLog.instance;
    ErrorLog.instance = ErrorLog(directory: () async => logDir);
  });

  tearDown(() async {
    await ErrorLog.instance.flush();
    ErrorLog.instance = previousLog;
    SheketDatabase.opener = openWithSchema;
    await (await SheketDatabase.open()).close();
    SheketDatabase.forget();
    if (await File(dbPath).exists()) await File(dbPath).delete();
    await logDir.delete(recursive: true);
  });

  Future<void> seedSensorEvent(DateTime start) async {
    final db = await SheketDatabase.open();
    await db.execute(
      'CREATE TABLE IF NOT EXISTS sensor_events ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT, event_type TEXT NOT NULL, '
      'start_ms INTEGER NOT NULL, end_ms INTEGER, status INTEGER)',
    );
    await db.insert('sensor_events', {
      'event_type': 'sleep_segment',
      'start_ms': start.millisecondsSinceEpoch,
      'end_ms': start.add(const Duration(hours: 7)).millisecondsSinceEpoch,
      'status': 0,
    });
  }

  final start = DateTime.utc(2026, 11, 14, 22);
  final end = DateTime.utc(2026, 11, 15, 6);

  test('version 3 night keeps its identity and awake breaks after reopening', () async {
    final repository = SqfliteNightRepository();
    final bedtime = DateTime(2026, 11, 14, 23);
    final wakeTime = DateTime(2026, 11, 15, 7);
    final night = await repository.upsertNight(
      start: bedtime,
      end: wakeTime,
      awakenings: 1,
      segments: [NightSegment(startUtc: bedtime, endUtc: wakeTime)],
    );
    final id = night.id!;
    final handle = await SheketDatabase.open();
    await handle.execute('DROP TABLE night_breaks');
    await handle.setVersion(3);
    await handle.close();
    SheketDatabase.forget();

    final migrated = SqfliteNightRepository();
    expect((await migrated.latestNight())!.id, id);
    expect(await migrated.segmentsForNight(id), hasLength(1));
    expect(await (await SheketDatabase.open()).getVersion(), 6);

    final pause = NightBreak(
      startUtc: DateTime(2026, 11, 15, 5, 30).toUtc(),
      endUtc: DateTime(2026, 11, 15, 6).toUtc(),
    );
    final withBreak = await migrated.addBreak(id, pause);
    expect(withBreak.duration, const Duration(hours: 7, minutes: 30));
    expect(withBreak.awakeBreakDuration, const Duration(minutes: 30));
    expect(withBreak.awakenings, 2);

    for (final invalid in [
      NightBreak(startUtc: bedtime.subtract(const Duration(minutes: 1)), endUtc: bedtime),
      NightBreak(startUtc: pause.endUtc, endUtc: pause.startUtc),
      NightBreak(startUtc: pause.endUtc, endUtc: pause.endUtc),
      NightBreak(startUtc: pause.startUtc, endUtc: wakeTime.add(const Duration(minutes: 1))),
      NightBreak(startUtc: pause.startUtc, endUtc: pause.endUtc),
    ]) {
      await expectLater(migrated.addBreak(id, invalid), throwsArgumentError);
    }

    await (await SheketDatabase.open()).close();
    SheketDatabase.forget();
    final reloaded = SqfliteNightRepository();
    final stored = (await reloaded.latestNight())!;
    expect(stored.breaks.single.startUtc, pause.startUtc);
    expect(stored.breaks.single.endUtc, pause.endUtc);
    final nights = await reloaded.nightsSince(bedtime);
    expect(
      encodeNightsCsv(nights),
      'תאריך,שעת שכיבה,שעת יקיצה,משך בדקות,התעוררויות,תחילת הפסקה,דקות הפסקה\n'
      '2026-11-14,23:00,07:00,450,2,05:30,30\n',
    );

    final afterSync = await reloaded.upsertNight(
      start: bedtime,
      end: DateTime(2026, 11, 15, 5),
      awakenings: 0,
      overwriteCorrected: false,
    );
    expect(afterSync.breaks, hasLength(1));
    expect(afterSync.endUtc, wakeTime.toUtc());

    final earlier = NightBreak(
      startUtc: DateTime(2026, 11, 15, 0, 15).toUtc(),
      endUtc: DateTime(2026, 11, 15, 0, 25).toUtc(),
    );
    await reloaded.addBreak(id, earlier);
    final twoBreaks = await reloaded.nightForSleepDate(bedtime);
    expect(twoBreaks!.awakenings, 3);
    expect(
      encodeNightsCsv([twoBreaks]),
      contains('תחילת הפסקה 2,דקות הפסקה 2\n'
          '2026-11-14,23:00,07:00,440,3,00:15,10,05:30,30\n'),
    );
    await reloaded.removeBreak(id, earlier);

    final restored = await reloaded.removeBreak(id, stored.breaks.single);
    expect(restored.duration, const Duration(hours: 8));
    expect(restored.awakenings, 1);
    expect((await reloaded.latestNight())!.breaks, isEmpty);
    expect(encodeNightsCsv([restored]), endsWith('480,1,,\n'));
  });

  test('a sensor query leaves the handle the repository uses open', () async {
    final repository = SqfliteNightRepository();
    await repository.upsertNight(start: start, end: end, awakenings: 1);
    final handle = await SheketDatabase.open();
    await seedSensorEvent(start);

    final events = await PlatformSensorSource().eventsSince(start.subtract(const Duration(days: 1)));

    expect(events, hasLength(1));
    expect(handle.isOpen, isTrue);
    expect(identical(await SheketDatabase.open(), handle), isTrue);
    expect(opens, 1);
  });

  test('a night correction written after a sensor query persists', () async {
    final repository = SqfliteNightRepository();
    final night = await repository.upsertNight(start: start, end: end, awakenings: 2);
    await PlatformSensorSource().eventsSince(start.subtract(const Duration(days: 1)));

    final correctedStart = start.add(const Duration(minutes: 30));
    await repository.upsertNight(
      start: correctedStart,
      end: end,
      awakenings: 0,
      corrected: true,
      nightId: night.id,
    );

    final stored = await SqfliteNightRepository().latestNight();
    expect(stored!.corrected, isTrue);
    expect(stored.startUtc, correctedStart);
    expect(reopenLines(), isEmpty);
    expect(opens, 1);
  });

  test('a closed handle triggers exactly one logged reopen and retry', () async {
    final repository = SqfliteNightRepository();
    await repository.upsertNight(start: start, end: end, awakenings: 1);
    // Some other code path closes the shared handle behind the repository.
    await (await SheketDatabase.open()).close();

    final stored = await repository.latestNight();

    expect(stored, isNotNull);
    expect(opens, 2);
    expect(reopenLines(), hasLength(1));
    expect(reopenLines().single, contains('op=latestNight'));

    // A handle that dies again on the retry fails instead of reopening twice.
    await expectLater(
      SheketDatabase.run('alwaysClosed', (db) async {
        await db.close();
        return db.query('nights');
      }),
      throwsA(isA<DatabaseException>().having((e) => e.isDatabaseClosedError(), 'closed', isTrue)),
    );
    expect(opens, 3);
    expect(reopenLines(), hasLength(2));
  });
}
