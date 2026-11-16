import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../data/night_repository.dart';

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

/// Source of raw [SensorEvent]s used to corroborate usage-derived nights.
abstract class SensorSource {
  /// Whether the ACTIVITY_RECOGNITION permission has already been granted.
  Future<bool> hasPermission();

  /// Requests the permission if needed, then registers for Sleep API
  /// updates. Returns whether registration succeeded.
  Future<bool> register();

  /// All [SensorEvent]s recorded at or after [since].
  Future<List<SensorEvent>> eventsSince(DateTime since);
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
  Future<bool> register() async {
    final registered = await _channel.invokeMethod<bool>('register');
    return registered ?? false;
  }

  @override
  Future<List<SensorEvent>> eventsSince(DateTime since) async {
    final dir = await getDatabasesPath();
    final path = p.join(dir, 'sheket.db');
    final db = await openDatabase(path);
    try {
      final rows = await db.query(
        'sensor_events',
        where: 'start_ms >= ?',
        whereArgs: [since.toUtc().millisecondsSinceEpoch],
        orderBy: 'start_ms ASC',
      );
      return rows.map(SensorEvent.fromRow).whereType<SensorEvent>().toList();
    } on DatabaseException {
      // The native side hasn't registered (and so never created the table)
      // yet.
      return const [];
    } finally {
      await db.close();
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

  void addEvent(SensorEvent event) => _events.add(event);

  @override
  Future<bool> hasPermission() async => permissionGranted;

  @override
  Future<bool> register() async {
    permissionGranted = true;
    return true;
  }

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

  final overlapRatio = (overlap.inMilliseconds / night.duration.inMilliseconds)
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
