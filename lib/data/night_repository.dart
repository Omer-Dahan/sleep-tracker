import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/error_log.dart';
import '../core/learned_bedtime.dart';
import '../core/models.dart';
import '../core/sensor_source.dart';
import '../core/sleep_algorithm.dart';
import '../core/sleep_window_preference.dart';
import '../core/usage_source.dart';

const _sensorCorroborationEnabledKey = 'sensor_corroboration_enabled';
const _lastLocalDataPruneKey = 'last_local_data_prune_ms';

/// How long a `sensor_events` row is kept before [NightRepository.pruneLocalData]
/// deletes it.
const sensorEventRetention = Duration(days: 30);

/// Minimum spacing between two runs of [NightRepository.pruneLocalData].
const _localDataPruneInterval = Duration(days: 1);

String sleepDateKey(DateTime start) {
  final local = start.toLocal();
  final date = DateTime(
    local.year,
    local.month,
    local.day - (local.hour < 12 ? 1 : 0),
  );
  return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}

/// A single night's sleep window, as persisted to storage.
class Night {
  const Night({
    this.id,
    required this.startUtc,
    required this.endUtc,
    required this.awakenings,
    this.corrected = false,
    required this.createdAt,
    this.sensorSupported,
    this.sensorConfidence,
    this.sensorConflict,
  });

  final int? id;
  final DateTime startUtc;
  final DateTime endUtc;
  final int awakenings;
  final bool corrected;
  final DateTime createdAt;

  /// Whether sensor data corroborates this night, or null if it hasn't been
  /// checked against sensor data yet. Set by [NightRepository.applyCorroboration].
  final bool? sensorSupported;

  /// Fraction (0.0 to 1.0) of this night covered by sensor sleep segments,
  /// or null if it hasn't been checked against sensor data yet.
  final double? sensorConfidence;

  /// Whether sensor data conflicts with this night, or null if it hasn't
  /// been checked against sensor data yet.
  final bool? sensorConflict;

  Duration get duration => endUtc.difference(startUtc);

  Night copyWith({
    int? id,
    bool? corrected,
    bool? sensorSupported,
    double? sensorConfidence,
    bool? sensorConflict,
  }) => Night(
    id: id ?? this.id,
    startUtc: startUtc,
    endUtc: endUtc,
    awakenings: awakenings,
    corrected: corrected ?? this.corrected,
    createdAt: createdAt,
    sensorSupported: sensorSupported ?? this.sensorSupported,
    sensorConfidence: sensorConfidence ?? this.sensorConfidence,
    sensorConflict: sensorConflict ?? this.sensorConflict,
  );

  Map<String, Object?> _toRow() => {
    'start_utc': startUtc.toUtc().millisecondsSinceEpoch,
    'end_utc': endUtc.toUtc().millisecondsSinceEpoch,
    'awakenings': awakenings,
    'corrected': corrected ? 1 : 0,
    'created_at': createdAt.toUtc().millisecondsSinceEpoch,
  };

  static Night _fromRow(Map<String, Object?> row) => Night(
    id: row['id'] as int?,
    startUtc: DateTime.fromMillisecondsSinceEpoch(
      row['start_utc']! as int,
      isUtc: true,
    ),
    endUtc: DateTime.fromMillisecondsSinceEpoch(
      row['end_utc']! as int,
      isUtc: true,
    ),
    awakenings: row['awakenings']! as int,
    corrected: (row['corrected']! as int) != 0,
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      row['created_at']! as int,
      isUtc: true,
    ),
    sensorSupported: row['sensor_supported'] == null
        ? null
        : (row['sensor_supported'] as int) != 0,
    sensorConfidence: row['sensor_confidence'] as double?,
    sensorConflict: row['sensor_conflict'] == null
        ? null
        : (row['sensor_conflict'] as int) != 0,
  );
}

/// A screen-off to screen-on segment that makes up part of a [Night].
class NightSegment {
  const NightSegment({required this.startUtc, required this.endUtc});

  final DateTime startUtc;
  final DateTime endUtc;
}

/// Counts wake sessions inside [window]: a wake session is a maximal run of
/// screen activity, starting at a SCREEN_INTERACTIVE event and ending at the
/// following SCREEN_NON_INTERACTIVE event (consecutive SCREEN_INTERACTIVE
/// events within one run count as a single session). Sessions shorter than
/// [awakeningSplitThreshold] are counted as awakenings; longer ones are the
/// split boundary already handled by [findSleepWindow] and are not counted.
/// A run left open by a missing trailing screen-off is not counted.
int countAwakenings(List<ScreenEvent> events, SleepWindow window) {
  final inWindow =
      events
          .where(
            (e) =>
                e.timestamp.isAfter(window.start) &&
                e.timestamp.isBefore(window.end),
          )
          .toList()
        ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

  var count = 0;
  DateTime? runStart;

  for (final event in inWindow) {
    switch (event.type) {
      case ScreenEventType.screenInteractive:
        runStart ??= event.timestamp;
      case ScreenEventType.screenNonInteractive:
        if (runStart != null) {
          if (event.timestamp.difference(runStart) < awakeningSplitThreshold) {
            count++;
          }
          runStart = null;
        }
      case ScreenEventType.keyguardShown:
      case ScreenEventType.keyguardHidden:
      case ScreenEventType.deviceShutdown:
        break;
    }
  }

  return count;
}

/// Persists [Night]s (and their [NightSegment]s) and derives them from raw
/// usage events via [findSleepWindow].
abstract class NightRepository {
  final _correctionRevision = ValueNotifier(0);

  Listenable get corrections => _correctionRevision;

  /// The most recently recorded night, or null if none exist yet.
  Future<Night?> latestNight();

  /// All nights whose start is on or after [since], ordered oldest-first.
  Future<List<Night>> nightsSince(DateTime since);

  /// The night assigned to the given local noon-to-noon sleep date.
  Future<Night?> nightForSleepDate(DateTime noon) async {
    final key = sleepDateKey(noon);
    for (final night in await nightsSince(noon)) {
      if (sleepDateKey(night.startUtc) == key) return night;
    }
    return null;
  }

  /// Inserts or replaces the night covering [start]'s noon-to-noon sleep date.
  ///
  /// If [overwriteCorrected] is false and the existing night for that date
  /// has already been marked [Night.corrected], the existing night is
  /// returned unchanged instead of being overwritten.
  /// When [nightId] is supplied, updates that row and preserves its sleep date.
  Future<Night> upsertNight({
    required DateTime start,
    required DateTime end,
    required int awakenings,
    List<NightSegment> segments = const [],
    bool corrected = false,
    bool overwriteCorrected = true,
    int? nightId,
  });

  /// The screen-off [NightSegment]s recorded for the night with [nightId].
  Future<List<NightSegment>> segmentsForNight(int nightId);

  /// Overwrites the persisted sensor corroboration for the night with
  /// [nightId]. Throws [StateError] if that night no longer exists.
  Future<void> applyCorroboration(int nightId, NightCorroboration corroboration);

  /// Deletes `sensor_events` rows older than [sensorEventRetention], keeping
  /// the native Sleep API log from growing forever.
  Future<void> deleteSensorEventsBefore(DateTime cutoff);

  /// Deletes segments whose night no longer exists.
  Future<void> deleteOrphanSegments();

  /// Bounds local storage growth: deletes sensor events older than
  /// [sensorEventRetention] and segments orphaned by a deleted night. A
  /// no-op if it already ran within [_localDataPruneInterval]; the last run
  /// time is stored in the same [SharedPreferences] settings as the other
  /// settings this repository keeps (e.g. [_sensorCorroborationEnabledKey]).
  Future<void> pruneLocalData({DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    final nowUtc = (now ?? DateTime.now()).toUtc();
    final lastMs = prefs.getInt(_lastLocalDataPruneKey);
    if (lastMs != null) {
      final last = DateTime.fromMillisecondsSinceEpoch(lastMs, isUtc: true);
      if (nowUtc.difference(last) < _localDataPruneInterval) return;
    }

    await deleteSensorEventsBefore(nowUtc.subtract(sensorEventRetention));
    await deleteOrphanSegments();
    await prefs.setInt(_lastLocalDataPruneKey, nowUtc.millisecondsSinceEpoch);
  }

  /// Computes and persists sensor corroboration, via [corroborateNight],
  /// for every night whose start falls within the last [days] days.
  Future<void> backfillSensorCorroboration(
    SensorSource source, {
    int days = 7,
    DateTime? now,
  }) async {
    final since = (now ?? DateTime.now()).toUtc().subtract(Duration(days: days));
    final nights = await nightsSince(since);
    if (nights.isEmpty) return;

    final events = await source.eventsSince(since);
    for (final night in nights) {
      final id = night.id;
      if (id == null) continue;
      await applyCorroboration(id, corroborateNight(night, events));
    }
  }

  /// Turns sensor corroboration on. The first time this is called for a
  /// given install, backfills the last [days] days of nights from [source]
  /// before leaving the feature enabled for future syncs.
  Future<void> enableSensorCorroboration(
    SensorSource source, {
    int days = 7,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_sensorCorroborationEnabledKey) ?? false) return;
    await backfillSensorCorroboration(source, days: days, now: now);
    await prefs.setBool(_sensorCorroborationEnabledKey, true);
  }

  /// Turns sensor corroboration off. Nights already corroborated keep their
  /// stored values; only future syncs stop checking sensor data.
  Future<void> disableSensorCorroboration() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_sensorCorroborationEnabledKey, false);
  }

  /// Whether sensor corroboration is currently turned on.
  Future<bool> isSensorCorroborationEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_sensorCorroborationEnabledKey) ?? false;
  }

  /// Reads [lookbackDays] of usage events day by day, runs [findSleepWindow]
  /// on each day, and upserts whatever nights are found.
  Future<void> syncFromUsageSource(
    UsageSource source, {
    int lookbackDays = 30,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final preferredWindow = SleepWindowPreference.read(prefs);
    final startOffset = Duration(
      minutes: prefs.getInt("offset_start_minutes") ?? 0,
    );
    final endOffset = Duration(
      minutes: prefs.getInt("offset_end_minutes") ?? 0,
    );
    final localNow = (now ?? DateTime.now()).toLocal();
    final today = DateTime(localNow.year, localNow.month, localNow.day);

    for (var i = lookbackDays; i >= 0; i--) {
      final dayStart = DateTime(today.year, today.month, today.day - i, 12);
      final dayEnd = DateTime(today.year, today.month, today.day - i + 1, 12);
      final events = await source.queryEvents(dayStart, dayEnd);
      if (events.isEmpty) continue;

      final history = preferredWindow == null
          ? await nightsSince(
              dayStart.subtract(const Duration(days: bedtimeLookbackDays)),
            )
          : const <Night>[];

      final window = findSleepWindow(
        events,
        preferredWindow: preferredWindow,
        learnedBedtime: averageBedtime(
          history
              .where((night) => night.startUtc.isBefore(dayStart))
              .map((night) => night.startUtc),
        ),
      );
      if (window == null) continue;

      final predictedStart = window.start.add(startOffset);
      final predictedEnd = window.end.add(endOffset);
      final validPrediction = predictedStart.isBefore(predictedEnd);
      var prediction = validPrediction
          ? SleepWindow(
              start: predictedStart,
              end: predictedEnd,
              segments: window.segments,
            )
          : window;
      if (preferredWindow != null) {
        prediction =
            trimSleepWindow(
              prediction,
              preferredWindow.boundsFor(window.start),
            ) ??
            window;
      }
      final start = prediction.start;
      final end = prediction.end;
      final awakenings = countAwakenings(
        events,
        SleepWindow(start: start, end: end),
      );

      await upsertNight(
        start: start,
        end: end,
        awakenings: awakenings,
        segments: prediction.segments
            .map(
              (segment) =>
                  NightSegment(startUtc: segment.start, endUtc: segment.end),
            )
            .toList(),
        overwriteCorrected: false,
      );
    }
  }
}

/// The one handle on the local `sheket.db` file, shared by the repository and
/// the sensor source for the whole process lifetime.
///
/// sqflite hands every `openDatabase` call on the same path the same
/// [Database] object, so a feature that closes "its" handle closes everyone's.
/// Nothing in the app may call `close()` on it; [run] reopens once if some
/// caller did anyway.
class SheketDatabase {
  SheketDatabase._();

  /// Opens the file with the full schema. Tests swap it to count reopens.
  @visibleForTesting
  static Future<Database> Function() opener = _openWithSchema;

  static Future<Database>? _handle;

  /// The shared handle, opened (and migrated) on first use.
  static Future<Database> open() {
    return _handle ??= opener().catchError((Object error) {
      _handle = null;
      throw error;
    });
  }

  /// Runs [operation] on the shared handle. If it fails because the handle
  /// was closed underneath it, drops the stale handle, logs the reopen,
  /// reopens once and retries; any other failure (or a second one) propagates.
  static Future<T> run<T>(
    String label,
    Future<T> Function(Database db) operation,
  ) async {
    try {
      return await operation(await open());
    } on DatabaseException catch (e) {
      if (!e.isDatabaseClosedError()) rethrow;
      ErrorLog.instance.trace('db.reopen', 'op=$label error=$e');
      _handle = null;
      return operation(await open());
    }
  }

  /// Forgets the cached handle without closing it, so a test starts clean.
  @visibleForTesting
  static void forget() => _handle = null;
}

Future<Database> _openWithSchema() async {
  final dir = await getDatabasesPath();
  final path = p.join(dir, 'sheket.db');
  return openDatabase(
      path,
      version: 3,
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute("ALTER TABLE nights ADD COLUMN sleep_date TEXT");
          final rows = await db.query(
            "nights",
            orderBy: "corrected DESC, id DESC",
          );
          final seen = <String>{};
          for (final row in rows) {
            final key = sleepDateKey(
              DateTime.fromMillisecondsSinceEpoch(row["start_utc"]! as int),
            );
            final id = row["id"]! as int;
            if (seen.add(key)) {
              await db.update(
                "nights",
                {"sleep_date": key},
                where: "id = ?",
                whereArgs: [id],
              );
            } else {
              await db.delete(
                "segments",
                where: "night_id = ?",
                whereArgs: [id],
              );
              await db.delete("nights", where: "id = ?", whereArgs: [id]);
            }
          }
          await db.execute(
            "CREATE UNIQUE INDEX nights_sleep_date ON nights(sleep_date)",
          );
        }
        if (oldVersion < 3) {
          await db.execute("ALTER TABLE nights ADD COLUMN sensor_supported INTEGER");
          await db.execute("ALTER TABLE nights ADD COLUMN sensor_confidence REAL");
          await db.execute("ALTER TABLE nights ADD COLUMN sensor_conflict INTEGER");
        }
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE nights (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            sleep_date TEXT NOT NULL UNIQUE,
            start_utc INTEGER NOT NULL,
            end_utc INTEGER NOT NULL,
            awakenings INTEGER NOT NULL,
            corrected INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            sensor_supported INTEGER,
            sensor_confidence REAL,
            sensor_conflict INTEGER
          )
        ''');
        await db.execute('''
          CREATE TABLE segments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            night_id INTEGER NOT NULL,
            start_utc INTEGER NOT NULL,
            end_utc INTEGER NOT NULL,
            FOREIGN KEY (night_id) REFERENCES nights (id) ON DELETE CASCADE
          )
        ''');
      },
    );
}

/// sqflite-backed [NightRepository] over the shared [SheketDatabase] handle
/// (a local `sheket.db` with a `nights` table and a `segments` table).
class SqfliteNightRepository extends NightRepository {
  SqfliteNightRepository({Database? database}) : _injectedDb = database;

  final Database? _injectedDb;

  Future<T> _run<T>(String label, Future<T> Function(Database db) operation) {
    final injected = _injectedDb;
    if (injected != null) return operation(injected);
    return SheketDatabase.run(label, operation);
  }

  @override
  Future<Night?> nightForSleepDate(DateTime noon) async {
    final rows = await _run(
      'nightForSleepDate',
      (db) => db.query(
        'nights',
        where: 'sleep_date = ?',
        whereArgs: [sleepDateKey(noon)],
        limit: 1,
      ),
    );
    return rows.isEmpty ? null : Night._fromRow(rows.single);
  }

  @override
  Future<Night?> latestNight() async {
    final rows = await _run(
      'latestNight',
      (db) => db.query('nights', orderBy: 'start_utc DESC', limit: 1),
    );
    if (rows.isEmpty) return null;
    return Night._fromRow(rows.first);
  }

  @override
  Future<List<Night>> nightsSince(DateTime since) async {
    final rows = await _run(
      'nightsSince',
      (db) => db.query(
        'nights',
        where: 'start_utc >= ?',
        whereArgs: [since.toUtc().millisecondsSinceEpoch],
        orderBy: 'start_utc ASC',
      ),
    );
    return rows.map(Night._fromRow).toList();
  }

  @override
  Future<List<NightSegment>> segmentsForNight(int nightId) async {
    final rows = await _run(
      'segmentsForNight',
      (db) => db.query(
        'segments',
        where: 'night_id = ?',
        whereArgs: [nightId],
        orderBy: 'start_utc ASC',
      ),
    );
    return rows
        .map(
          (row) => NightSegment(
            startUtc: DateTime.fromMillisecondsSinceEpoch(
              row['start_utc']! as int,
              isUtc: true,
            ),
            endUtc: DateTime.fromMillisecondsSinceEpoch(
              row['end_utc']! as int,
              isUtc: true,
            ),
          ),
        )
        .toList();
  }

  @override
  Future<void> applyCorroboration(
    int nightId,
    NightCorroboration corroboration,
  ) async {
    final updated = await _run(
      'applyCorroboration',
      (db) => db.update(
        'nights',
        {
          'sensor_supported': corroboration.supported ? 1 : 0,
          'sensor_confidence': corroboration.confidence,
          'sensor_conflict': corroboration.conflict ? 1 : 0,
        },
        where: 'id = ?',
        whereArgs: [nightId],
      ),
    );
    if (updated == 0) {
      throw StateError("Night $nightId no longer exists");
    }
  }

  @override
  Future<void> deleteSensorEventsBefore(DateTime cutoff) async {
    try {
      await _run(
        'deleteSensorEventsBefore',
        (db) => db.delete(
          'sensor_events',
          where: 'start_ms < ?',
          whereArgs: [cutoff.toUtc().millisecondsSinceEpoch],
        ),
      );
    } on DatabaseException {
      // The native side hasn't registered (and so never created the table)
      // yet; nothing to prune.
    }
  }

  @override
  Future<void> deleteOrphanSegments() => _run(
    'deleteOrphanSegments',
    (db) => db.delete(
      'segments',
      where: 'night_id NOT IN (SELECT id FROM nights)',
    ),
  );

  @override
  Future<Night> upsertNight({
    required DateTime start,
    required DateTime end,
    required int awakenings,
    List<NightSegment> segments = const [],
    bool corrected = false,
    bool overwriteCorrected = true,
    int? nightId,
  }) async {
    final key = sleepDateKey(start);

    final night = Night(
      startUtc: start.toUtc(),
      endUtc: end.toUtc(),
      awakenings: awakenings,
      corrected: corrected,
      createdAt: DateTime.now().toUtc(),
    );

    final saved = await _run('upsertNight', (db) => db.transaction<Night>((txn) async {
      final existing = await txn.query(
        'nights',
        where: nightId == null ? 'sleep_date = ?' : 'id = ?',
        whereArgs: [nightId ?? key],
        limit: 1,
      );

      if (nightId != null && existing.isEmpty) {
        throw StateError("Night $nightId no longer exists");
      }
      int id;
      if (existing.isNotEmpty) {
        final existingNight = Night._fromRow(existing.first);
        if (existingNight.corrected && !overwriteCorrected) {
          return existingNight;
        }
        id = existingNight.id!;
        await txn.update(
          'nights',
          night._toRow(),
          where: 'id = ?',
          whereArgs: [id],
        );
        await txn.delete('segments', where: 'night_id = ?', whereArgs: [id]);
      } else {
        id = await txn.insert('nights', {...night._toRow(), 'sleep_date': key});
      }

      for (final segment in segments) {
        await txn.insert('segments', {
          'night_id': id,
          'start_utc': segment.startUtc.toUtc().millisecondsSinceEpoch,
          'end_utc': segment.endUtc.toUtc().millisecondsSinceEpoch,
        });
      }

      return night.copyWith(id: id);
    }));
    if (corrected) _correctionRevision.value++;
    return saved;
  }
}

/// In-memory [NightRepository] for tests and development without a real
/// database.
class InMemoryNightRepository extends NightRepository {
  final List<Night> _nights = [];
  final Map<int, List<NightSegment>> _segmentsByNightId = {};
  int _nextId = 1;
  final Map<int, String> _sleepDates = {};

  @override
  Future<List<NightSegment>> segmentsForNight(int nightId) async {
    return _segmentsByNightId[nightId] ?? const [];
  }

  @override
  Future<Night?> nightForSleepDate(DateTime noon) async {
    final key = sleepDateKey(noon);
    for (final night in _nights) {
      if (_sleepDates[night.id] == key) return night;
    }
    return null;
  }

  @override
  Future<Night?> latestNight() async {
    if (_nights.isEmpty) return null;
    return _nights.reduce((a, b) => a.startUtc.isAfter(b.startUtc) ? a : b);
  }

  @override
  Future<List<Night>> nightsSince(DateTime since) async {
    final result = _nights.where((n) => !n.startUtc.isBefore(since)).toList()
      ..sort((a, b) => a.startUtc.compareTo(b.startUtc));
    return result;
  }

  @override
  Future<Night> upsertNight({
    required DateTime start,
    required DateTime end,
    required int awakenings,
    List<NightSegment> segments = const [],
    bool corrected = false,
    bool overwriteCorrected = true,
    int? nightId,
  }) async {
    final index = _nights.indexWhere(
      (n) => nightId == null
          ? _sleepDates[n.id] == sleepDateKey(start)
          : n.id == nightId,
    );

    if (nightId != null && index < 0) {
      throw StateError("Night $nightId no longer exists");
    }

    if (index >= 0 && _nights[index].corrected && !overwriteCorrected) {
      return _nights[index];
    }

    final existing = index >= 0 ? _nights[index] : null;
    final night = Night(
      id: existing?.id ?? _nextId++,
      startUtc: start.toUtc(),
      endUtc: end.toUtc(),
      awakenings: awakenings,
      corrected: corrected,
      createdAt: DateTime.now().toUtc(),
      sensorSupported: existing?.sensorSupported,
      sensorConfidence: existing?.sensorConfidence,
      sensorConflict: existing?.sensorConflict,
    );

    if (index >= 0) {
      _nights[index] = night;
    } else {
      _nights.add(night);
    }
    _sleepDates.putIfAbsent(night.id!, () => sleepDateKey(start));
    _segmentsByNightId[night.id!] = segments;
    if (corrected) _correctionRevision.value++;
    return night;
  }

  @override
  Future<void> applyCorroboration(
    int nightId,
    NightCorroboration corroboration,
  ) async {
    final index = _nights.indexWhere((n) => n.id == nightId);
    if (index < 0) {
      throw StateError("Night $nightId no longer exists");
    }
    _nights[index] = _nights[index].copyWith(
      sensorSupported: corroboration.supported,
      sensorConfidence: corroboration.confidence,
      sensorConflict: corroboration.conflict,
    );
  }

  @override
  Future<void> deleteSensorEventsBefore(DateTime cutoff) async {
    // No sensor_events storage in memory: nothing to prune.
  }

  @override
  Future<void> deleteOrphanSegments() async {
    final liveIds = _nights.map((n) => n.id).toSet();
    _segmentsByNightId.removeWhere((id, _) => !liveIds.contains(id));
  }
}
