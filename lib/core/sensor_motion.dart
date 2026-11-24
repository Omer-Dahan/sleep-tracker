import 'sensor_source.dart';

/// How much meaningful motion [sensorMotionInWindow] found inside a window.
class SensorMotionInWindow {
  const SensorMotionInWindow({
    required this.hasMeaningfulMotion,
    required this.motionStretchCount,
    required this.stillFraction,
    required this.hasCoverage,
  });

  /// No sensor event at all overlapped the window: there is nothing to
  /// judge, so every other field reads as "still" by default. Callers must
  /// check this before trusting [stillFraction] or [hasMeaningfulMotion] as
  /// evidence of stillness -- absence of data is never evidence of it.
  static const noCoverage = SensorMotionInWindow(
    hasMeaningfulMotion: false,
    motionStretchCount: 0,
    stillFraction: 1.0,
    hasCoverage: false,
  );

  /// Whether at least one meaningful-motion stretch overlaps the window.
  final bool hasMeaningfulMotion;

  /// Count of distinct meaningful-motion stretches overlapping the window,
  /// after merging ones that touch or overlap each other.
  final int motionStretchCount;

  /// Fraction of the window (0.0-1.0) not covered by meaningful motion.
  final double stillFraction;

  /// Whether any sensor event actually overlaps the window.
  final bool hasCoverage;
}

/// A candidate night is rejected as motion, not sleep, when less than this
/// fraction of the window is still -- i.e. when motion was the majority of
/// the window, not a minority intrusion into it.
const motionRejectStillFractionThreshold = 0.5;

class _Interval {
  _Interval(this.start, this.end);
  final DateTime start;
  final DateTime end;
}

List<_Interval> _clippedAndMerged(
  List<_Interval> raw,
  DateTime start,
  DateTime end,
) {
  final clipped = <_Interval>[];
  for (final interval in raw) {
    final clippedStart = interval.start.isBefore(start) ? start : interval.start;
    final clippedEnd = interval.end.isAfter(end) ? end : interval.end;
    if (clippedEnd.isAfter(clippedStart)) clipped.add(_Interval(clippedStart, clippedEnd));
  }
  clipped.sort((a, b) => a.start.compareTo(b.start));
  final merged = <_Interval>[];
  for (final interval in clipped) {
    if (merged.isNotEmpty && !interval.start.isAfter(merged.last.end)) {
      if (interval.end.isAfter(merged.last.end)) {
        merged[merged.length - 1] = _Interval(merged.last.start, interval.end);
      }
    } else {
      merged.add(interval);
    }
  }
  return merged;
}

/// Finds meaningful motion -- waking/activity, as the Sleep API itself
/// reports it -- inside `[start, end)`.
///
/// Exact rule for what counts as a motion stretch:
/// - a [SleepSegmentEvent] whose `status` is anything other than
///   `STATUS_SUCCESSFUL` (1): the platform looked at that stretch and did
///   not detect sleep in it, i.e. classified it as out-of-bed/awake;
/// - a [SleepClassifyEvent] with `confidence` below 50, the same
///   more-likely-awake-than-asleep cutoff used as the asleep threshold in
///   [corroborateNight]. Classify events are periodic point samples, not
///   spans, so each one is treated as covering the time up to the next
///   sample (or the window end for the last one that falls inside it).
///
/// Successful sleep segments and confident classify samples count as still.
/// [events] need not be sorted or pre-filtered to the window; anything
/// outside `[start, end)` is ignored. No sensor event at all overlapping
/// the window returns [SensorMotionInWindow.noCoverage] -- absence of data,
/// never evidence of stillness.
SensorMotionInWindow sensorMotionInWindow(
  List<SensorEvent> events,
  DateTime start,
  DateTime end,
) {
  final windowDuration = end.difference(start);
  if (!windowDuration.isNegative && windowDuration > Duration.zero) {
    final coverage = <_Interval>[];
    final motion = <_Interval>[];

    for (final event in events.whereType<SleepSegmentEvent>()) {
      if (event.endUtc.isAfter(start) && event.startUtc.isBefore(end)) {
        coverage.add(_Interval(event.startUtc, event.endUtc));
        if (!event.isSuccessful) motion.add(_Interval(event.startUtc, event.endUtc));
      }
    }

    final classify = events.whereType<SleepClassifyEvent>().toList()
      ..sort((a, b) => a.timestampUtc.compareTo(b.timestampUtc));
    for (var i = 0; i < classify.length; i++) {
      final sampleStart = classify[i].timestampUtc;
      final sampleEnd = i + 1 < classify.length ? classify[i + 1].timestampUtc : end;
      if (sampleEnd.isAfter(start) && sampleStart.isBefore(end)) {
        coverage.add(_Interval(sampleStart, sampleEnd));
        if (classify[i].confidence < 50) motion.add(_Interval(sampleStart, sampleEnd));
      }
    }

    final mergedCoverage = _clippedAndMerged(coverage, start, end);
    if (mergedCoverage.isNotEmpty) {
      final mergedMotion = _clippedAndMerged(motion, start, end);
      final motionDuration = mergedMotion.fold(
        Duration.zero,
        (sum, interval) => sum + interval.end.difference(interval.start),
      );
      final stillFraction = 1.0 -
          (motionDuration.inMicroseconds / windowDuration.inMicroseconds).clamp(0.0, 1.0);
      return SensorMotionInWindow(
        hasMeaningfulMotion: mergedMotion.isNotEmpty,
        motionStretchCount: mergedMotion.length,
        stillFraction: stillFraction,
        hasCoverage: true,
      );
    }
  }
  return SensorMotionInWindow.noCoverage;
}
