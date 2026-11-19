import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import '../data/night_repository.dart';
import 'error_log.dart';

/// A raw event recorded from Android's Activity Recognition Sleep API,
/// mirroring a row of the native `sensor_events` table ([SensorEventsDatabase]
/// in `MainActivity.kt`'s companion files).
sealed class SensorEvent {
  const SensorEvent();

  /// Builds the matching [SensorEvent] from a `sensor_events` table row, or
  /// null for a row of an event type this app version doesn't know about.
  static SensorEvent? fromRow(Map<String, Object?> row) {
    switch (row['event_type']) {
      case 'sleep_segment':
        return SleepSegmentEvent(
          startUtc: DateTime.fromMillisecondsSinceEpoch(
            row['start_ms']! as int,
            isUtc: true,
          ),
          endUtc: DateTime.fromMillisecondsSinceEpoch(
            row['end_ms']! as int,
            isUtc: true,
          ),
          status: row['status'] as int? ?? 0,
        );
      case 'sleep_classify':
        return SleepClassifyEvent(
          timestampUtc: DateTime.fromMillisecondsSinceEpoch(
            row['start_ms']! as int,
            isUtc: true,
          ),
          confidence: row['confidence'] as int? ?? 0,
          motion: row['motion'] as int? ?? 0,
          light: row['light'] as int? ?? 0,
        );
      default:
        return null;
    }
  }
}

/// A sleep/wake span reported by the Sleep API.
class SleepSegmentEvent extends SensorEvent {
  const SleepSegmentEvent({
    required this.startUtc,
    required this.endUtc,
    required this.status,
  });

  final DateTime startUtc;
  final DateTime endUtc;

  /// Android's `SleepSegmentEvent.status`; `STATUS_SUCCESSFUL` is 1, any
  /// other value means the segment carries no usable sleep/wake signal.
  final int status;

  bool get isSuccessful => status == 1;
}

/// A point-in-time sleep/wake classification reported by the Sleep API.
class SleepClassifyEvent extends SensorEvent {
  const SleepClassifyEvent({
    required this.timestampUtc,
    required this.confidence,
    required this.motion,
    required this.light,
  });

  final DateTime timestampUtc;

  /// 0-100 confidence that the device owner was asleep at [timestampUtc].
  final int confidence;
  final int motion;
  final int light;
}

/// The typed outcome of a sensor registration request, so the UI can show
/// the right explanation instead of a bare success/failure bool.
enum SensorRegistrationCode { success, permissionDenied, cancelled, unavailable, requestFailed }

/// Mirrors [SensorRegistrationCode] with the failure message attached for
/// [SensorRegistrationCode.requestFailed].
class SensorRegistrationOutcome {
  const SensorRegistrationOutcome(this.code, [this.message]);

  static const success = SensorRegistrationOutcome(SensorRegistrationCode.success);
  static const permissionDenied = SensorRegistrationOutcome(SensorRegistrationCode.permissionDenied);
  static const cancelled = SensorRegistrationOutcome(SensorRegistrationCode.cancelled);
  static const unavailable = SensorRegistrationOutcome(SensorRegistrationCode.unavailable);

  final SensorRegistrationCode code;
  final String? message;
}

/// Source of raw [SensorEvent]s used to corroborate usage-derived nights.
abstract class SensorSource {
  /// Whether the ACTIVITY_RECOGNITION permission has already been granted.
  Future<bool> hasPermission();

  /// Requests the permission if needed, then registers for Sleep API
  /// updates.
  Future<SensorRegistrationOutcome> register();

  /// Stops the Sleep API updates [register] started. Called when sensor
  /// corroboration is turned off, so the registration (and the broadcasts
  /// and battery cost behind it) doesn't keep running after the feature is
  /// disabled.
  Future<void> unregister();

  /// All [SensorEvent]s recorded at or after [since].
  Future<List<SensorEvent>> eventsSince(DateTime since);
}

/// Max time to wait on [SensorSource.register] or [SensorSource.hasPermission]
/// before giving up on them. Guards callers against a hung native channel
/// (or, in tests, a fake whose future never completes) blocking the UI
/// forever instead of landing on a terminal state.
const sensorSourceCallTimeout = Duration(seconds: 5);

/// Bounds [SensorSource.register] and [SensorSource.hasPermission] to
/// [sensorSourceCallTimeout], regardless of implementation, so callers
/// always get a terminal result.
extension BoundedSensorSource on SensorSource {
  /// [register], but timing out to [SensorRegistrationOutcome.unavailable]
  /// (with a reason) instead of hanging past [sensorSourceCallTimeout].
  Future<SensorRegistrationOutcome> registerBounded() {
    return register().timeout(
      sensorSourceCallTimeout,
      onTimeout: () => const SensorRegistrationOutcome(
        SensorRegistrationCode.unavailable,
        'timed out waiting for the sensor source to respond',
      ),
    );
  }

  /// [hasPermission], but timing out to `false` instead of hanging past
  /// [sensorSourceCallTimeout].
  Future<bool> hasPermissionBounded() {
    return hasPermission().timeout(sensorSourceCallTimeout, onTimeout: () => false);
  }
}

/// Talks to the native `sheket/sensors` MethodChannel for permission and
/// registration, and reads events straight out of the `sensor_events` table
/// that the native side writes into the shared `sheket.db` file.
class PlatformSensorSource implements SensorSource {
  PlatformSensorSource() : _channel = const MethodChannel('sheket/sensors');

  final MethodChannel _channel;

  @override
  Future<bool> hasPermission() async {
    final granted = await _channel.invokeMethod<bool>('hasPermission');
    return granted ?? false;
  }

  @override
  Future<SensorRegistrationOutcome> register() async {
    final log = ErrorLog.instance;
    log.trace('sensor.native.start', 'method=register');
    try {
      await _channel.invokeMethod<bool>('register');
      log.trace('sensor.native.reply', 'code=ok');
      return SensorRegistrationOutcome.success;
    } on PlatformException catch (e) {
      log.trace('sensor.native.reply', 'code=${e.code} message=${e.message}');
      switch (e.code) {
        case 'permission_denied':
          return SensorRegistrationOutcome.permissionDenied;
        case 'cancelled':
          return SensorRegistrationOutcome.cancelled;
        case 'unavailable':
          return SensorRegistrationOutcome.unavailable;
        default:
          return SensorRegistrationOutcome(SensorRegistrationCode.requestFailed, e.message ?? e.code);
      }
    } catch (e) {
      log.trace('sensor.native.reply', 'code=exception error=$e');
      return SensorRegistrationOutcome(SensorRegistrationCode.requestFailed, e.toString());
    }
  }

  @override
  Future<void> unregister() async {
    final log = ErrorLog.instance;
    log.trace('sensor.native.start', 'method=unregister');
    try {
      await _channel.invokeMethod<void>('unregister');
      log.trace('sensor.native.reply', 'code=ok');
    } catch (e) {
      // Best effort: turning the feature off must succeed locally even if
      // the native side couldn't drop the registration.
      log.trace('sensor.native.reply', 'code=exception error=$e');
    }
  }

  @override
  Future<List<SensorEvent>> eventsSince(DateTime since) async {
    // The shared handle the repository uses. Never close it here: sqflite
    // returns the same object for the same path, so closing it would break
    // every later night write.
    try {
      final rows = await SheketDatabase.run(
        'sensor.eventsSince',
        (db) => db.query(
          'sensor_events',
          where: 'start_ms >= ?',
          whereArgs: [since.toUtc().millisecondsSinceEpoch],
          orderBy: 'start_ms ASC',
        ),
      );
      return rows.map(SensorEvent.fromRow).whereType<SensorEvent>().toList();
    } on DatabaseException {
      // The native side hasn't registered (and so never created the table)
      // yet.
      return const [];
    }
  }
}

/// In-memory stand-in for [PlatformSensorSource], for tests and development
/// without the real Sleep API.
class FakeSensorSource implements SensorSource {
  FakeSensorSource([List<SensorEvent>? events])
    : _events = List.of(events ?? const []);

  final List<SensorEvent> _events;
  bool permissionGranted = false;

  /// What [register] should report; tests set this to simulate the other
  /// outcomes native registration can return.
  SensorRegistrationOutcome registerOutcome = SensorRegistrationOutcome.success;

  void addEvent(SensorEvent event) => _events.add(event);

  @override
  Future<bool> hasPermission() async => permissionGranted;

  @override
  Future<SensorRegistrationOutcome> register() async {
    if (registerOutcome.code == SensorRegistrationCode.success) {
      permissionGranted = true;
    }
    return registerOutcome;
  }

  @override
  Future<void> unregister() async {}

  @override
  Future<List<SensorEvent>> eventsSince(DateTime since) async {
    return _events.where((event) => !_timestampOf(event).isBefore(since)).toList();
  }

  DateTime _timestampOf(SensorEvent event) => switch (event) {
    SleepSegmentEvent(startUtc: final start) => start,
    SleepClassifyEvent(timestampUtc: final timestamp) => timestamp,
  };
}

/// How confidently sensor data corroborates (or conflicts with) a
/// usage-derived [Night].
class NightCorroboration {
  const NightCorroboration({
    required this.supported,
    required this.confidence,
    required this.overlapMinutes,
    required this.conflict,
  });

  /// No sensor event at all overlapped the night window.
  static const noData = NightCorroboration(
    supported: false,
    confidence: 0,
    overlapMinutes: 0,
    conflict: false,
  );

  /// Sensor data agrees the device owner was asleep for most of the window:
  /// the sleep segments overlap at least 60% of it and the mean classify
  /// confidence inside it is at least 0.5.
  final bool supported;

  /// Mean [SleepClassifyEvent.confidence] (scaled to 0.0-1.0) across classify
  /// events inside the window, or 0.0 if there were none.
  final double confidence;

  /// Minutes of the window covered by successful sensor sleep segments.
  final int overlapMinutes;

  /// The sensor segments say the device owner was mostly awake (more than
  /// 40% of the window uncovered) while usage data says they were asleep.
  final bool conflict;
}

/// A night is supported when sensor sleep segments overlap at least this
/// fraction of the window.
const _overlapSupportThreshold = 0.60;

/// ...and the mean classify confidence inside the window is at least this.
const _confidenceSupportThreshold = 0.5;

/// Merges [events] against [night]'s window per the sensor-corroboration
/// merge rule: sums the overlap between successful [SleepSegmentEvent]s and
/// the window (merging overlapping segments first, so a gap-filled run of
/// short segments can't inflate the ratio past 1.0), and averages the
/// [SleepClassifyEvent.confidence] of classify events inside the window.
/// No sensor event at all overlapping the window means there's no data for
/// this night. Otherwise, an overlap ratio below [_overlapSupportThreshold]
/// means the sensor reports the device owner mostly awake, which conflicts
/// with the usage-derived night; at or above it, the night is supported
/// only if the mean classify confidence also clears
/// [_confidenceSupportThreshold].
NightCorroboration corroborateNight(Night night, List<SensorEvent> events) {
  final segments =
      events
          .whereType<SleepSegmentEvent>()
          .where(
            (event) =>
                event.isSuccessful &&
                event.endUtc.isAfter(night.startUtc) &&
                event.startUtc.isBefore(night.endUtc),
          )
          .toList()
        ..sort((a, b) => a.startUtc.compareTo(b.startUtc));

  final classifications = events.whereType<SleepClassifyEvent>().where(
    (event) =>
        !event.timestampUtc.isBefore(night.startUtc) &&
        event.timestampUtc.isBefore(night.endUtc),
  );

  if (segments.isEmpty && classifications.isEmpty) {
    return NightCorroboration.noData;
  }

  var overlap = Duration.zero;
  DateTime? mergedStart;
  DateTime? mergedEnd;

  void flush() {
    final start = mergedStart;
    final end = mergedEnd;
    if (start == null || end == null) return;
    final clampedStart = start.isBefore(night.startUtc) ? night.startUtc : start;
    final clampedEnd = end.isAfter(night.endUtc) ? night.endUtc : end;
    overlap += clampedEnd.difference(clampedStart);
  }

  for (final segment in segments) {
    if (mergedStart == null || mergedEnd == null) {
      mergedStart = segment.startUtc;
      mergedEnd = segment.endUtc;
    } else if (!segment.startUtc.isAfter(mergedEnd)) {
      if (segment.endUtc.isAfter(mergedEnd)) mergedEnd = segment.endUtc;
    } else {
      flush();
      mergedStart = segment.startUtc;
      mergedEnd = segment.endUtc;
    }
  }
  flush();

  final window = night.endUtc.difference(night.startUtc);
  final overlapRatio = (overlap.inMilliseconds / window.inMilliseconds)
      .clamp(0.0, 1.0);
  final meanConfidence = classifications.isEmpty
      ? 0.0
      : classifications.map((event) => event.confidence / 100).reduce((a, b) => a + b) /
            classifications.length;

  final conflict = overlapRatio < _overlapSupportThreshold;
  final supported = !conflict && meanConfidence >= _confidenceSupportThreshold;

  return NightCorroboration(
    supported: supported,
    confidence: meanConfidence,
    overlapMinutes: overlap.inMinutes,
    conflict: conflict,
  );
}
