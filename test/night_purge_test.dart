import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:sheket/core/error_log.dart';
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
  late Database db;
  late ErrorLog previousLog;
  late Directory logDir;
  late FakePurgeMarker marker;

  Future<int> insertNight({
    required String sleepDate,
    required DateTime start,
    required DateTime end,
    bool corrected = false,
  }) async {
    final id = await db.insert('nights', {
      'sleep_date': sleepDate,
      'start_utc': start.toUtc().millisecondsSinceEpoch,
      'end_utc': end.toUtc().millisecondsSinceEpoch,
      'awakenings': 0,
      'corrected': corrected ? 1 : 0,
      'created_at': start.toUtc().millisecondsSinceEpoch,
    });
    await db.insert('segments', {
      'night_id': id,
      'start_utc': start.toUtc().millisecondsSinceEpoch,
      'end_utc': end.toUtc().millisecondsSinceEpoch,
    });
    await db.insert('night_breaks', {
      'night_id': id,
      'start_utc': start.toUtc().add(const Duration(minutes: 10)).millisecondsSinceEpoch,
      'end_utc': start.toUtc().add(const Duration(minutes: 15)).millisecondsSinceEpoch,
    });
    return id;
  }

  setUp(() async {
    marker = FakePurgeMarker();
    SheketDatabase.forget();
    dbPath = p.join(await getDatabasesPath(), 'sheket.db');
    if (await File(dbPath).exists()) await File(dbPath).delete();
    db = await SheketDatabase.open();
    logDir = await Directory.systemTemp.createTemp('night_purge_test');
    previousLog = ErrorLog.instance;
    ErrorLog.instance = ErrorLog(directory: () async => logDir);
  });

  tearDown(() async {
    await ErrorLog.instance.flush();
    ErrorLog.instance = previousLog;
    await db.close();
    SheketDatabase.forget();
    if (await File(dbPath).exists()) await File(dbPath).delete();
    await logDir.delete(recursive: true);
  });

  test('an uncorrected 12:03 night is deleted along with its segments and breaks', () async {
    final start = DateTime(2026, 11, 20, 12, 3);
    final end = start.add(const Duration(hours: 1));
    final id = await insertNight(sleepDate: '2026-11-20', start: start, end: end);

    await purgeMiddayNightsFromDb(db, marker: marker);

    expect(await db.query('nights', where: 'id = ?', whereArgs: [id]), isEmpty);
    expect(await db.query('segments', where: 'night_id = ?', whereArgs: [id]), isEmpty);
    expect(await db.query('night_breaks', where: 'night_id = ?', whereArgs: [id]), isEmpty);
    expect(ErrorLog.instance.lines.any((l) => l.contains('night.purge') && l.contains('count=1')), isTrue);
  });

  test('a corrected 12:03 night survives and traces night.purge_skipped', () async {
    final start = DateTime(2026, 11, 20, 12, 3);
    final end = start.add(const Duration(hours: 1));
    final id = await insertNight(
      sleepDate: '2026-11-20',
      start: start,
      end: end,
      corrected: true,
    );

    await purgeMiddayNightsFromDb(db, marker: marker);

    expect(await db.query('nights', where: 'id = ?', whereArgs: [id]), hasLength(1));
    expect(await db.query('segments', where: 'night_id = ?', whereArgs: [id]), hasLength(1));
    expect(await db.query('night_breaks', where: 'night_id = ?', whereArgs: [id]), hasLength(1));
    expect(
      ErrorLog.instance.lines.any((l) => l.contains('night.purge_skipped') && l.contains('id=$id')),
      isTrue,
    );
  });

  test('a normal 23:00 night is untouched', () async {
    final start = DateTime(2026, 11, 20, 23, 0);
    final end = start.add(const Duration(hours: 8));
    final id = await insertNight(sleepDate: '2026-11-20', start: start, end: end);

    await purgeMiddayNightsFromDb(db, marker: marker);

    expect(await db.query('nights', where: 'id = ?', whereArgs: [id]), hasLength(1));
    expect(await db.query('segments', where: 'night_id = ?', whereArgs: [id]), hasLength(1));
    expect(await db.query('night_breaks', where: 'night_id = ?', whereArgs: [id]), hasLength(1));
  });

  test('running the purge twice deletes once and the second run does nothing', () async {
    final start = DateTime(2026, 11, 20, 12, 3);
    final end = start.add(const Duration(hours: 1));
    final id = await insertNight(sleepDate: '2026-11-20', start: start, end: end);

    await purgeMiddayNightsFromDb(db, marker: marker);
    expect(await db.query('nights', where: 'id = ?', whereArgs: [id]), isEmpty);
    final linesAfterFirstRun = ErrorLog.instance.lines.length;

    await purgeMiddayNightsFromDb(db, marker: marker);
    expect(ErrorLog.instance.lines.length, linesAfterFirstRun);
  });
}
