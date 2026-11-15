import 'models.dart';

/// A candidate sleep window: the screen-off span from the moment the screen
/// turned off (SCREEN_OFF) to the moment it was next used for 20 minutes or
/// more (SCREEN_ON), absorbing any shorter awakenings in between.
class SleepWindow {
  const SleepWindow({
    required this.start,
    required this.end,
    this.segments = const [],
  });

  final DateTime start;
  final DateTime end;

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

bool _startsInNightWindow(DateTime start) {
  final hour = start.toLocal().hour;
  return hour >= 20 || hour < 4;
}

/// Finds the best sleep window among the given screen events: the longest
/// SCREEN_OFF to SCREEN_ON gap that starts between 20:00 and 04:00 local
/// time and lasts at least 3 hours. Returns null if no segment qualifies.
SleepWindow? findSleepWindow(List<ScreenEvent> events) {
  final candidates = _rawSegments(events).where(
    (segment) =>
        _startsInNightWindow(segment.start) &&
        segment.duration >= _minSleepDuration,
  );

  SleepWindow? best;
  for (final candidate in candidates) {
    if (best == null || candidate.duration > best.duration) {
      best = candidate;
    }
  }
  return best;
}
