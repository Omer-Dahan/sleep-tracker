import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/error_log.dart';
import '../core/learned_bedtime.dart';
import '../core/models.dart';
import '../core/nap.dart';
import '../core/sensor_motion.dart';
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
    required int awakenings,
    this.breaks = const [],
    this.corrected = false,
    required this.createdAt,
    this.sensorSupported,
    this.sensorConfidence,
    this.sensorConflict,
  }) : detectedAwakenings = awakenings;

  final int? id;
  final DateTime startUtc;
  final DateTime endUtc;
  final int detectedAwakenings;
  final List<NightBreak> breaks;

  int get awakenings => detectedAwakenings + breaks.length;

  Duration get awakeBreakDuration =>
      breaks.fold(Duration.zero, (total, pause) => total + pause.duration);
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

  Duration get duration => endUtc.difference(startUtc) - awakeBreakDuration;

  Night copyWith({
    int? id,
    bool? corrected,
    bool? sensorSupported,
    double? sensorConfidence,
    bool? sensorConflict,
    List<NightBreak>? breaks,
  }) => Night(
    id: id ?? this.id,
    startUtc: startUtc,
    endUtc: endUtc,
    awakenings: detectedAwakenings,
    breaks: breaks ?? this.breaks,
    corrected: corrected ?? this.corrected,
    createdAt: createdAt,
    sensorSupported: sensorSupported ?? this.sensorSupported,
    sensorConfidence: sensorConfidence ?? this.sensorConfidence,
    sensorConflict: sensorConflict ?? this.sensorConflict,
  );

  Map<String, Object?> _toRow() => {
    'start_utc': startUtc.toUtc().millisecondsSinceEpoch,
    'end_utc': endUtc.toUtc().millisecondsSinceEpoch,
    'awakenings': detectedAwakenings,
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

class NightBreak {
  const NightBreak({required this.startUtc, required this.endUtc});

  final DateTime startUtc;
  final DateTime endUtc;

  Duration get duration => endUtc.difference(startUtc);

  bool fits(DateTime start, DateTime end) =>
      !startUtc.isBefore(start) &&
      !endUtc.isAfter(end) &&
      endUtc.millisecondsSinceEpoch > startUtc.millisecondsSinceEpoch;

  bool overlaps(NightBreak other) =>
      startUtc.isBefore(other.endUtc) && endUtc.isAfter(other.startUtc);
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
      case ScreenEventType.userInteraction:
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
  final _nightRevision = ValueNotifier(0);

  Listenable get corrections => _correctionRevision;

  /// Fires whenever a night is written: after [upsertNight] actually
  /// persists (not when it short-circuits on an existing corrected night)
  /// and after a sync that stored anything. Distinct from [corrections],
  /// which only fires for a hand-made correction.
  Listenable get nightChanges => _nightRevision;

  /// Bumps [nightChanges]. Called by every [upsertNight] implementation once
  /// it has actually persisted a night, and by callers (e.g. the app shell's
  /// resume sync) that want listeners notified even when the widget tree
  /// that will reload was recreated between the write and the notification.
  void notifyNightChanged() => _nightRevision.value++;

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

  Future<Night> addBreak(int nightId, NightBreak pause);

  Future<Night> removeBreak(int nightId, NightBreak pause);

  void _validateBreak(Night night, NightBreak pause) {
    if (!pause.fits(night.startUtc, night.endUtc) ||
        night.breaks.any(pause.overlaps)) {
      throw ArgumentError(
        'The break must fit inside the night without overlapping another break',
      );
    }
  }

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

  /// One-time cleanup of nights stored before the start bracket in
  /// [withinStartBracket] existed: a night whose local start falls outside
  /// it can no longer be produced by the detector, so it is not a real
  /// night. Guarded by [marker], so it only does real work once.
  ///
  /// [marker] defaults to the real `SharedPreferences`-backed marker; tests
  /// pass their own so this method never reads or writes the global
  /// `SharedPreferences` mock state every other test in the file also uses.
  Future<void> purgeMiddayNights({PurgeMarker marker = const SharedPreferencesPurgeMarker()});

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
  /// on each day that has no stored night yet, and upserts whatever nights
  /// are found. A day that already has a stored night is left untouched:
  /// the detector never re-runs on it, so a later scan cannot overwrite it.
  Future<void> syncFromUsageSource(
    UsageSource source, {
    SensorSource? sensorSource,
    int lookbackDays = 30,
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final sensorAvailable = sensorSource != null &&
        (prefs.getBool(_sensorCorroborationEnabledKey) ?? false) &&
        await sensorSource.hasPermissionBounded();
    final preferredWindow = SleepWindowPreference.read(prefs);
    final startOffset = Duration(
      minutes: prefs.getInt("offset_start_minutes") ?? 0,
    );
    final endOffset = Duration(
      minutes: prefs.getInt("offset_end_minutes") ?? 0,
    );
    final localNow = (now ?? DateTime.now()).toLocal();
    final today = DateTime(localNow.year, localNow.month, localNow.day);

    var skippedExisting = 0;
    for (var i = lookbackDays; i >= 0; i--) {
      final dayStart = DateTime(today.year, today.month, today.day - i, 12);
      final dayEnd = DateTime(today.year, today.month, today.day - i + 1, 12);
      if (await nightForSleepDate(dayStart) != null) {
        skippedExisting++;
        continue;
      }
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

      if (sensorAvailable) {
        final sensorEvents = await sensorSource.eventsSince(start);
        final motion = sensorMotionInWindow(sensorEvents, start, end);
        if (motion.hasCoverage && motion.stillFraction < motionRejectStillFractionThreshold) {
          ErrorLog.instance.trace(
            'sleep.start.motion_rejected',
            'start=${start.toIso8601String()} end=${end.toIso8601String()} '
                'still_fraction=${motion.stillFraction.toStringAsFixed(2)}',
          );
          continue;
        }
      }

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
    ErrorLog.instance.trace(
      'sync.existing_nights_skipped',
      'count=$skippedExisting',
    );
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

  /// Opens the file with the full schema. Tests swap it to count reopens
  /// or to point at a path of their own.
  @visibleForTesting
  static Future<Database> Function() opener = _openWithSchema;

  /// The opener used by [opener] before any test overrides it.
  @visibleForTesting
  static Future<Database> Function() get defaultOpener => _openWithSchema;

  /// Builds an opener that opens the full schema at [path] instead of the
  /// production `sheket.db` location, so each test can own its own file.
  @visibleForTesting
  static Future<Database> Function() openerAtPath(String path) =>
      () => _openWithSchemaAtPath(path);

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
  return _openWithSchemaAtPath(p.join(dir, 'sheket.db'));
}

Future<Database> _openWithSchemaAtPath(String path) async {
  return openDatabase(
      path,
      version: 6,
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
        if (oldVersion < 4) await _createNightBreaks(db);
        if (oldVersion < 5) await _createNaps(db);
        if (oldVersion < 6) await _createStartUtcIndex(db);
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
        await _createNightBreaks(db);
        await _createNaps(db);
        await _createStartUtcIndex(db);
      },
    );
}

/// Whether [purgeMiddayNightsFromDb] has already run, read and set by a
/// [PurgeMarker]. A crash mid-purge leaves this unset, so the next launch
/// retries.
const purgeMiddayNightsMarkerKey = 'purge_midday_nights_v1';

/// Where [purgeMiddayNightsFromDb] records that it already ran, so a second
/// call is a no-op. Injectable so every test gets its own marker instead of
/// sharing the `SharedPreferences` singleton with every other test in the
/// process.
abstract class PurgeMarker {
  Future<bool> read();
  Future<void> write();
}

/// The production [PurgeMarker]: backed by the app's `SharedPreferences`.
class SharedPreferencesPurgeMarker implements PurgeMarker {
  const SharedPreferencesPurgeMarker();

  @override
  Future<bool> read() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(purgeMiddayNightsMarkerKey) ?? false;
  }

  @override
  Future<void> write() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(purgeMiddayNightsMarkerKey, true);
  }
}

/// A night whose local start falls outside [withinStartBracket], or whose
/// duration exceeds 14 hours, cannot be a real night under today's detector
/// and predates this bracket. Deletes every such night (and its segments and
/// `night_breaks` rows) in one transaction, except a night the user
/// corrected by hand, which is kept and traced as `night.purge_skipped`.
///
/// Guarded by [marker] so the one indexed read of `nights.start_utc` this
/// needs happens once ever, not on every open; the marker is only written
/// after the delete transaction commits.
Future<void> purgeMiddayNightsFromDb(
  Database db, {
  PurgeMarker marker = const SharedPreferencesPurgeMarker(),
}) async {
  if (await marker.read()) return;

  final rows = await db.query(
    'nights',
    columns: ['id', 'sleep_date', 'start_utc', 'end_utc', 'corrected'],
    orderBy: 'start_utc',
  );

  final toDelete = <int>[];
  final purgedDates = <String>[];
  for (final row in rows) {
    final startUtc = DateTime.fromMillisecondsSinceEpoch(row['start_utc']! as int, isUtc: true);
    final endUtc = DateTime.fromMillisecondsSinceEpoch(row['end_utc']! as int, isUtc: true);
    final isMidday = !withinStartBracket(startUtc.toLocal()) ||
        endUtc.difference(startUtc) > const Duration(hours: 14);
    if (!isMidday) continue;

    final id = row['id']! as int;
    if ((row['corrected']! as int) != 0) {
      ErrorLog.instance.trace('night.purge_skipped', 'id=$id');
      continue;
    }
    toDelete.add(id);
    purgedDates.add(row['sleep_date']! as String);
  }

  if (toDelete.isNotEmpty) {
    final placeholders = List.filled(toDelete.length, '?').join(',');
    await db.transaction((txn) async {
      await txn.delete('segments', where: 'night_id IN ($placeholders)', whereArgs: toDelete);
      await txn.delete('night_breaks', where: 'night_id IN ($placeholders)', whereArgs: toDelete);
      await txn.delete('nights', where: 'id IN ($placeholders)', whereArgs: toDelete);
    });
  }
  ErrorLog.instance.trace('night.purge', 'count=${toDelete.length} dates=${purgedDates.join(',')}');

  await marker.write();
}

/// Lets [SqfliteNightRepository.purgeMiddayNights] read every night's start
/// time without a full table scan.
Future<void> _createStartUtcIndex(Database db) =>
    db.execute('CREATE INDEX IF NOT EXISTS nights_start_utc ON nights(start_utc)');

Future<void> _createNightBreaks(Database db) => db.execute('''
  CREATE TABLE night_breaks (
    night_id INTEGER NOT NULL REFERENCES nights (id) ON DELETE CASCADE,
    start_utc INTEGER NOT NULL,
    end_utc INTEGER NOT NULL CHECK (end_utc > start_utc),
    PRIMARY KEY (night_id, start_utc)
  )
''');

/// Naps are per-timer, so unlike `nights` there is no unique constraint on
/// `sleep_date`: several naps can land on the same day.
Future<void> _createNaps(Database db) => db.execute('''
  CREATE TABLE IF NOT EXISTS naps (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    sleep_date TEXT NOT NULL,
    start_utc INTEGER NOT NULL,
    planned_minutes INTEGER NOT NULL,
    ring_utc INTEGER NOT NULL,
    ended_utc INTEGER,
    status TEXT NOT NULL,
    preset_name TEXT,
    created_at INTEGER NOT NULL
  )
''');

/// sqflite-backed [NightRepository] over the shared [SheketDatabase] handle
/// for the local `sheket.db` file.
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
    final nights = await _readNights(
      'nightForSleepDate',
      where: 'sleep_date = ?',
      whereArgs: [sleepDateKey(noon)],
      orderBy: 'id',
      limit: 1,
    );
    return nights.firstOrNull;
  }

  @override
  Future<Night?> latestNight() async {
    final nights = await _readNights(
      'latestNight',
      orderBy: 'start_utc DESC',
      limit: 1,
    );
    return nights.firstOrNull;
  }

  @override
  Future<List<Night>> nightsSince(DateTime since) => _readNights(
    'nightsSince',
    where: 'start_utc >= ?',
    whereArgs: [since.millisecondsSinceEpoch],
    orderBy: 'start_utc ASC',
  );

  Future<List<Night>> _readNights(
    String label, {
    String? where,
    List<Object>? whereArgs,
    required String orderBy,
    int? limit,
  }) => _run(label, (db) async {
    final rows = await db.rawQuery(
      'SELECT night.*, pause.start_utc AS break_start, pause.end_utc AS break_end '
      'FROM (SELECT * FROM nights '
      '${where == null ? '' : 'WHERE $where '}'
      'ORDER BY $orderBy ${limit == null ? '' : 'LIMIT $limit'}) AS night '
      'LEFT JOIN night_breaks AS pause ON pause.night_id = night.id '
      'ORDER BY night.$orderBy, pause.start_utc',
      whereArgs,
    );
    final nights = <int, Night>{};
    final breaks = <int, List<NightBreak>>{};
    for (final row in rows) {
      final id = row['id']! as int;
      nights.putIfAbsent(id, () => Night._fromRow(row));
      final start = row['break_start'] as int?;
      if (start != null) {
        (breaks[id] ??= []).add(
          _breakFromEpoch(start, row['break_end']! as int),
        );
      }
    }
    return [
      for (final night in nights.values)
        if (breaks[night.id] case final pauses?)
          night.copyWith(breaks: List.unmodifiable(pauses))
        else
          night,
    ];
  });

  Future<Night> _withBreaks(Transaction txn, Map<String, Object?> row) async {
    final breaks = await txn.query(
      'night_breaks',
      where: 'night_id = ?',
      whereArgs: [row['id']],
      orderBy: 'start_utc',
    );
    return Night._fromRow(row).copyWith(
      breaks: List.unmodifiable(
        breaks.map(
          (pause) => _breakFromEpoch(
            pause['start_utc']! as int,
            pause['end_utc']! as int,
          ),
        ),
      ),
    );
  }

  NightBreak _breakFromEpoch(int start, int end) => NightBreak(
    startUtc: DateTime.fromMillisecondsSinceEpoch(start, isUtc: true),
    endUtc: DateTime.fromMillisecondsSinceEpoch(end, isUtc: true),
  );

  @override
  Future<Night> addBreak(int nightId, NightBreak pause) =>
      _changeBreaks(nightId, (txn, night) async {
        _validateBreak(night, pause);
        await txn.insert('night_breaks', {
          'night_id': nightId,
          'start_utc': pause.startUtc.millisecondsSinceEpoch,
          'end_utc': pause.endUtc.millisecondsSinceEpoch,
        });
      });

  @override
  Future<Night> removeBreak(int nightId, NightBreak pause) => _changeBreaks(
    nightId,
    (txn, night) => txn.delete(
      'night_breaks',
      where: 'night_id = ? AND start_utc = ? AND end_utc = ?',
      whereArgs: [
        nightId,
        pause.startUtc.millisecondsSinceEpoch,
        pause.endUtc.millisecondsSinceEpoch,
      ],
    ),
  );

  Future<Night> _changeBreaks(
    int nightId,
    Future<void> Function(Transaction, Night) change,
  ) async {
    final night = await _run(
      'changeBreaks',
      (db) => db.transaction((txn) async {
        final rows = await txn.query(
          'nights',
          where: 'id = ?',
          whereArgs: [nightId],
        );
        if (rows.isEmpty) throw StateError('Night $nightId no longer exists');
        final row = rows.single;
        await change(txn, await _withBreaks(txn, row));
        return _withBreaks(txn, row);
      }),
    );
    _correctionRevision.value++;
    return night;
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
  Future<void> purgeMiddayNights({PurgeMarker marker = const SharedPreferencesPurgeMarker()}) =>
      _run('purgeMiddayNights', (db) => purgeMiddayNightsFromDb(db, marker: marker));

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

    var persisted = false;
    final saved = await _run(
      'upsertNight',
      (db) => db.transaction<Night>((txn) async {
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
        List<NightBreak> breaks = const [];
        if (existing.isNotEmpty) {
          final existingNight = await _withBreaks(txn, existing.first);
          if (existingNight.corrected && !overwriteCorrected) {
            return existingNight;
          }
          breaks = existingNight.breaks;
          if (breaks.any((pause) => !pause.fits(start, end))) {
            if (!overwriteCorrected) return existingNight;
            throw ArgumentError('The night must contain its awake breaks');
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
          id = await txn.insert('nights', {
            ...night._toRow(),
            'sleep_date': key,
          });
        }
        persisted = true;

        for (final segment in segments) {
          await txn.insert('segments', {
            'night_id': id,
            'start_utc': segment.startUtc.toUtc().millisecondsSinceEpoch,
            'end_utc': segment.endUtc.toUtc().millisecondsSinceEpoch,
          });
        }

        return night.copyWith(id: id, breaks: breaks);
      }),
    );
    if (corrected) _correctionRevision.value++;
    if (persisted) notifyNightChanged();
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
  Future<Night> addBreak(int nightId, NightBreak pause) async =>
      _changeBreaks(nightId, (night) {
        _validateBreak(night, pause);
        return night.copyWith(
          breaks: List.unmodifiable(
            [...night.breaks, pause]
              ..sort((a, b) => a.startUtc.compareTo(b.startUtc)),
          ),
        );
      });

  @override
  Future<Night> removeBreak(int nightId, NightBreak pause) async =>
      _changeBreaks(
        nightId,
        (night) => night.copyWith(
          breaks: List.unmodifiable(
            night.breaks.where(
              (entry) =>
                  entry.startUtc != pause.startUtc ||
                  entry.endUtc != pause.endUtc,
            ),
          ),
        ),
      );

  Night _changeBreaks(int nightId, Night Function(Night) change) {
    final index = _nights.indexWhere((night) => night.id == nightId);
    if (index < 0) throw StateError('Night $nightId no longer exists');
    final night = _nights[index] = change(_nights[index]);
    _correctionRevision.value++;
    return night;
  }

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
    final breaks = existing?.breaks ?? const <NightBreak>[];
    if (breaks.any((pause) => !pause.fits(start, end))) {
      if (!overwriteCorrected) return existing!;
      throw ArgumentError('The night must contain its awake breaks');
    }
    final night = Night(
      breaks: breaks,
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
    notifyNightChanged();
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

  @override
  Future<void> purgeMiddayNights({PurgeMarker marker = const SharedPreferencesPurgeMarker()}) async {
    // Only ever seeded with nights the detector could have produced today.
  }
}

/// How long a `running` nap is allowed to sit past its ring time before
/// [NapRepository.pendingNapThatDied] treats it as dead.
const napDeadAfter = Duration(minutes: 30);

/// Persists [Nap]s, each its own row in the `naps` table. Unlike
/// [NightRepository], nothing here ever reads or writes `nights`.
abstract class NapRepository {
  /// Inserts a new `running` nap starting at [start] and returns it.
  Future<Nap> startNap({
    required DateTime start,
    required int plannedMinutes,
    required DateTime ringAt,
    String? presetName,
  });

  /// Marks the nap with [id] `completed`, recording [endedAt].
  Future<Nap> completeNap(int id, DateTime endedAt);

  /// Marks the nap with [id] `cancelled`, recording [endedAt].
  Future<Nap> cancelNap(int id, DateTime endedAt);

  /// Updates the `running` nap with [id] to ring at [ringAt], after a snooze.
  Future<Nap> updateRing(int id, DateTime ringAt);

  /// The `running` nap, if any.
  Future<Nap?> runningNap();

  /// All naps whose sleep date matches [day], oldest first.
  Future<List<Nap>> napsOn(DateTime day);

  /// The most recently started naps, newest first.
  Future<List<Nap>> recentNaps({int limit = 20});

  /// Closes any `running` nap whose ring time is more than [napDeadAfter]
  /// old, as `completed` with `endedUtc` set to its ring time, so a crash
  /// mid-nap never leaves a nap running forever. Returns the naps it closed.
  Future<List<Nap>> pendingNapThatDied({DateTime? now});
}

/// sqflite-backed [NapRepository] over the shared [SheketDatabase] handle.
class SqfliteNapRepository extends NapRepository {
  SqfliteNapRepository({Database? database}) : _injectedDb = database;

  final Database? _injectedDb;

  Future<T> _run<T>(String label, Future<T> Function(Database db) operation) {
    final injected = _injectedDb;
    if (injected != null) return operation(injected);
    return SheketDatabase.run(label, operation);
  }

  @override
  Future<Nap> startNap({
    required DateTime start,
    required int plannedMinutes,
    required DateTime ringAt,
    String? presetName,
  }) async {
    final nap = Nap(
      sleepDate: sleepDateKey(start),
      startUtc: start.toUtc(),
      plannedMinutes: plannedMinutes,
      ringUtc: ringAt.toUtc(),
      status: NapStatus.running,
      presetName: presetName,
      createdAt: DateTime.now().toUtc(),
    );
    final id = await _run('startNap', (db) => db.insert('naps', nap.toRow()));
    return nap.copyWith(id: id);
  }

  @override
  Future<Nap> completeNap(int id, DateTime endedAt) =>
      _closeNap(id, endedAt, NapStatus.completed);

  @override
  Future<Nap> cancelNap(int id, DateTime endedAt) =>
      _closeNap(id, endedAt, NapStatus.cancelled);

  Future<Nap> _closeNap(int id, DateTime endedAt, NapStatus status) =>
      _run('closeNap', (db) async {
        final updated = await db.update(
          'naps',
          {
            'ended_utc': endedAt.toUtc().millisecondsSinceEpoch,
            'status': status.name,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
        if (updated == 0) throw StateError('Nap $id no longer exists');
        final rows = await db.query('naps', where: 'id = ?', whereArgs: [id]);
        return Nap.fromRow(rows.single);
      });

  @override
  Future<Nap> updateRing(int id, DateTime ringAt) => _run('updateRing', (db) async {
    final updated = await db.update(
      'naps',
      {'ring_utc': ringAt.toUtc().millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: [id],
    );
    if (updated == 0) throw StateError('Nap $id no longer exists');
    final rows = await db.query('naps', where: 'id = ?', whereArgs: [id]);
    return Nap.fromRow(rows.single);
  });

  @override
  Future<Nap?> runningNap() async {
    final rows = await _run(
      'runningNap',
      (db) => db.query(
        'naps',
        where: 'status = ?',
        whereArgs: [NapStatus.running.name],
        orderBy: 'start_utc DESC',
        limit: 1,
      ),
    );
    return rows.isEmpty ? null : Nap.fromRow(rows.single);
  }

  @override
  Future<List<Nap>> napsOn(DateTime day) async {
    final rows = await _run(
      'napsOn',
      (db) => db.query(
        'naps',
        where: 'sleep_date = ?',
        whereArgs: [sleepDateKey(day)],
        orderBy: 'start_utc ASC',
      ),
    );
    return rows.map(Nap.fromRow).toList();
  }

  @override
  Future<List<Nap>> recentNaps({int limit = 20}) async {
    final rows = await _run(
      'recentNaps',
      (db) => db.query('naps', orderBy: 'start_utc DESC', limit: limit),
    );
    return rows.map(Nap.fromRow).toList();
  }

  @override
  Future<List<Nap>> pendingNapThatDied({DateTime? now}) async {
    final cutoff = (now ?? DateTime.now()).toUtc().subtract(napDeadAfter);
    return _run('pendingNapThatDied', (db) async {
      final rows = await db.query(
        'naps',
        where: 'status = ? AND ring_utc < ?',
        whereArgs: [NapStatus.running.name, cutoff.millisecondsSinceEpoch],
      );
      final stale = rows.map(Nap.fromRow).toList();
      for (final nap in stale) {
        await db.update(
          'naps',
          {
            'ended_utc': nap.ringUtc.millisecondsSinceEpoch,
            'status': NapStatus.completed.name,
          },
          where: 'id = ?',
          whereArgs: [nap.id],
        );
      }
      return [
        for (final nap in stale)
          nap.copyWith(status: NapStatus.completed, endedUtc: nap.ringUtc),
      ];
    });
  }
}
