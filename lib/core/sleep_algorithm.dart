import 'error_log.dart';
import 'models.dart';
import 'sleep_window_preference.dart';

/// A candidate sleep window: the screen-off span from the moment the screen
/// turned off (SCREEN_OFF) to the moment it was next used for 20 minutes or
/// more (SCREEN_ON), absorbing any shorter awakenings in between.
class SleepWindow {
  const SleepWindow({
    required this.start,
    required this.end,
    this.segments = const [],
    this.observedEnd,
  });

  final DateTime start;
  final DateTime end;
  final DateTime? observedEnd;

  /// The actual screen-off spans, excluding brief screen-on awakenings.
  final List<SleepWindow> segments;

  Duration get duration => end.difference(start);

  @override
  String toString() => 'SleepWindow($start -> $end, $duration)';
}

const _minSleepDuration = Duration(hours: 3);

/// A screen-on usage shorter than this is an awakening; this long or more
/// splits the night into separate sleep windows instead.
const awakeningSplitThreshold = Duration(minutes: 20);

/// Splits a chronologically-sorted list of screen events into raw SCREEN_OFF
/// to SCREEN_ON segments. A screen-on usage shorter than 20 minutes is an
/// awakening and does not split the segment; 20 minutes or more does. Only
/// SCREEN_ON/SCREEN_OFF events count; keyguard events are ignored.
List<SleepWindow> _rawSegments(List<ScreenEvent> events) {
  final sorted = List<ScreenEvent>.of(events)
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

  final segments = <SleepWindow>[];
  final screenOff = <SleepWindow>[];
  DateTime? segStart;
  DateTime? segEnd;
  DateTime? offStart;
  DateTime? lastScreenOn;

  void closeWindow({bool uncertain = false}) {
    final end = uncertain ? lastScreenOn : segEnd;
    if (segStart != null && end != null) {
      segments.add(
        SleepWindow(start: segStart!, end: end, segments: List.of(screenOff)),
      );
    }
    screenOff.clear();
    segStart = null;
    segEnd = null;
    offStart = null;
    lastScreenOn = null;
  }

  DateTime? previousEvent;
  for (final event in sorted) {
    final gap = previousEvent == null
        ? Duration.zero
        : event.timestamp.difference(previousEvent);
    if (event.type == ScreenEventType.deviceShutdown ||
        gap > const Duration(hours: 12)) {
      // Pending screen-off time across a shutdown or missing history is uncertain.
      closeWindow(uncertain: true);
    }
    previousEvent = event.timestamp;
    switch (event.type) {
      case ScreenEventType.screenNonInteractive:
        if (segEnd != null &&
            event.timestamp.difference(segEnd!) >= awakeningSplitThreshold) {
          closeWindow();
        }
        segStart ??= event.timestamp;
        offStart ??= event.timestamp;
      case ScreenEventType.screenInteractive:
        if (segStart != null) lastScreenOn = event.timestamp;
        if (offStart != null) {
          screenOff.add(SleepWindow(start: offStart!, end: event.timestamp));
          segEnd = event.timestamp;
          offStart = null;
        }
      case ScreenEventType.deviceShutdown:
      case ScreenEventType.keyguardShown:
      case ScreenEventType.keyguardHidden:
        break;
    }
  }

  closeWindow(uncertain: offStart != null);

  return segments;
}

const _fallbackEarliestStart = Duration(hours: 21);
const _bedtimeLead = Duration(minutes: 60);

/// Finds the longest overnight screen-off window that still spans at least
/// three hours after applying the bedtime floor.
SleepWindow? findSleepWindow(
  List<ScreenEvent> events, {
  Duration? learnedBedtime,
  SleepWindowPreference? preferredWindow,
}) {
  if (preferredWindow != null) {
    SleepWindow? best;
    for (final candidate in _rawSegments(events)) {
      if (candidate.duration < _minSleepDuration) continue;
      final bounds = preferredWindow.boundsFor(candidate.start);
      final clipped = trimSleepWindow(candidate, bounds);
      if (clipped != null &&
          (best == null || clipped.duration > best.duration)) {
        best = clipped;
      }
    }
    return best;
  }
  final earliestStart = learnedBedtime == null
      ? _fallbackEarliestStart
      : learnedBedtime - _bedtimeLead;

  final floorMinutes = earliestStart.inMinutes % (24 * 60);

  SleepWindow? best;
  SleepWindow? original;
  for (final candidate in _rawSegments(events)) {
    if (candidate.duration < _minSleepDuration ||
        (original != null && candidate.duration <= original.duration)) {
      continue;
    }

    final local = candidate.start.toLocal();
    if (local.hour >= 4 && local.hour < 12) continue;
    final floor = DateTime(
      local.year,
      local.month,
      local.day - (local.hour < 12 ? 1 : 0) + (floorMinutes < 12 * 60 ? 1 : 0),
      floorMinutes ~/ 60,
      floorMinutes % 60,
    );
    var window = candidate;
    if (candidate.start.isBefore(floor)) {
      window = _trimStart(candidate, floor, events);
      final reason = !floor.isBefore(candidate.end)
          ? 'floor_at_or_after_end'
          : window.duration < _minSleepDuration
          ? 'trim_below_minimum'
          : window.start.toLocal().hour >= 4 && window.start.toLocal().hour < 12
          ? 'trim_outside_start_hours'
          : null;
      if (reason != null) {
        ErrorLog.instance.trace(
          'sleep.start.floor_skipped',
          'start=${local.toIso8601String()} floor=${floor.toIso8601String()} '
              'reason=$reason',
        );
        window = candidate;
      }
    }
    best = window;
    original = candidate;
  }

  if (best != null && best.start != original!.start) {
    ErrorLog.instance.trace(
      'sleep.start.trim',
      'original_start=${original.start.toLocal().toIso8601String()} '
          'trimmed_start=${best.start.toLocal().toIso8601String()}',
    );
  }
  return best;
}

SleepWindow _trimStart(
  SleepWindow window,
  DateTime floor,
  List<ScreenEvent> events,
) {
  if (!floor.isBefore(window.end)) return window;
  DateTime? firstOff;
  for (final event in events) {
    final at = event.timestamp;
    if (event.type == ScreenEventType.screenNonInteractive &&
        !at.isBefore(floor) &&
        at.isBefore(window.end) &&
        (firstOff == null || at.isBefore(firstOff))) {
      firstOff = at;
    }
  }

  // With no later screen-off, the floor can fall inside an uninterrupted span.
  final start = firstOff ?? floor;
  final segments = [
    for (final segment in window.segments)
      if (segment.end.isAfter(start))
        SleepWindow(
          start: segment.start.isBefore(start) ? start : segment.start,
          end: segment.end,
        ),
  ];
  return SleepWindow(start: start, end: window.end, segments: segments);
}

SleepWindow? trimSleepWindow(
  SleepWindow window,
  ({DateTime floor, DateTime ceiling}) bounds,
) {
  final start = window.start.isBefore(bounds.floor)
      ? bounds.floor
      : window.start;
  final end = window.end.isAfter(bounds.ceiling) ? bounds.ceiling : window.end;
  if (!start.isBefore(end)) return null;
  if (start.isAtSameMomentAs(window.start) &&
      end.isAtSameMomentAs(window.end)) {
    return window;
  }
  if (!start.isAtSameMomentAs(window.start)) {
    ErrorLog.instance.trace(
      'sleep.start.trim',
      'original_start=${window.start.toLocal().toIso8601String()} '
          'trimmed_start=${start.toLocal().toIso8601String()}',
    );
  }
  if (!end.isAtSameMomentAs(window.end)) {
    ErrorLog.instance.trace(
      'sleep.end.trim',
      'original_end=${window.end.toLocal().toIso8601String()} '
          'trimmed_end=${end.toLocal().toIso8601String()}',
    );
  }
  return SleepWindow(
    start: start,
    end: end,
    observedEnd: window.observedEnd ?? window.end,
    segments: [
      for (final segment in window.segments)
        if (segment.end.isAfter(start) && segment.start.isBefore(end))
          SleepWindow(
            start: segment.start.isBefore(start) ? start : segment.start,
            end: segment.end.isAfter(end) ? end : segment.end,
          ),
    ],
  );
}
