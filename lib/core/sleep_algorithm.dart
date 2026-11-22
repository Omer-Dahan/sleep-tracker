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
/// awakening and does not split the segment; 20 minutes or more does.
List<({SleepWindow window, DateTime? awakeSince})> _rawSegments(
  List<ScreenEvent> events, {
  bool includeInteractions = false,
}) {
  final sorted = List<ScreenEvent>.of(events)
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

  final segments = <({SleepWindow window, DateTime? awakeSince})>[];
  final screenOff = <SleepWindow>[];
  DateTime? segStart;
  DateTime? segEnd;
  DateTime? offStart;
  DateTime? lastScreenOn;
  DateTime? awakeSince;

  void closeWindow({bool uncertain = false}) {
    final end = uncertain ? lastScreenOn : segEnd;
    if (segStart != null && end != null) {
      segments.add((
        window: SleepWindow(
          start: segStart!,
          end: end,
          segments: List.of(screenOff),
        ),
        awakeSince: awakeSince,
      ));
    }
    screenOff.clear();
    segStart = null;
    segEnd = null;
    offStart = null;
    lastScreenOn = null;
    awakeSince = null;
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
        if (offStart == null &&
            segEnd != null &&
            event.timestamp.difference(segEnd!) >= awakeningSplitThreshold) {
          final splitAt = segEnd;
          closeWindow();
          awakeSince = splitAt;
        }
        segStart ??= event.timestamp;
        offStart ??= event.timestamp;
      case ScreenEventType.keyguardHidden:
      case ScreenEventType.userInteraction:
        if (!includeInteractions) break;
        continue screenOn;
      screenOn:
      case ScreenEventType.screenInteractive:
        if (segStart != null) lastScreenOn = event.timestamp;
        if (offStart != null) {
          screenOff.add(SleepWindow(start: offStart!, end: event.timestamp));
          segEnd = event.timestamp;
          offStart = null;
        }
      case ScreenEventType.deviceShutdown:
      case ScreenEventType.keyguardShown:
        break;
    }
  }

  closeWindow(uncertain: offStart != null);

  return segments;
}

const _fallbackEarliestStart = Duration(hours: 21);
const _bedtimeLead = Duration(minutes: 60);

/// A night may only start in this stretch of the day: from the fallback
/// bedtime floor's lead-in through the morning cut. A gap outside it is
/// never a night, no matter how long it is or what the learned bedtime is —
/// the bracket is a fixed sanity check, independent of [findSleepWindow]'s
/// per-night floor.
final _startBracketBegin = _fallbackEarliestStart - _bedtimeLead;
const _startBracketEnd = Duration(hours: 4);

/// Whether a night may start at [local] (a local-time [DateTime]) at all,
/// per the fixed sanity bracket above. Shared with the one-time purge of
/// nights stored before this bracket existed, so the two rules can never
/// drift apart.
bool withinStartBracket(DateTime local) {
  final minutesOfDay = local.hour * 60 + local.minute;
  return minutesOfDay >= _startBracketBegin.inMinutes ||
      minutesOfDay < _startBracketEnd.inMinutes;
}

/// Finds the longest overnight screen-off window that still spans at least
/// three hours after applying the bedtime floor.
SleepWindow? findSleepWindow(
  List<ScreenEvent> events, {
  Duration? learnedBedtime,
  SleepWindowPreference? preferredWindow,
}) {
  if (preferredWindow != null) {
    return _findPreferredWindow(events, preferredWindow);
  }
  final earliestStart = learnedBedtime == null
      ? _fallbackEarliestStart
      : learnedBedtime - _bedtimeLead;

  final floorMinutes = earliestStart.inMinutes % (24 * 60);

  SleepWindow? best;
  SleepWindow? original;
  for (final (window: candidate, awakeSince: _) in _rawSegments(events)) {
    if (candidate.duration < _minSleepDuration ||
        (original != null && candidate.duration <= original.duration)) {
      continue;
    }

    final local = candidate.start.toLocal();
    if (!withinStartBracket(local)) continue;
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
          : !withinStartBracket(window.start.toLocal())
          ? 'trim_outside_start_hours'
          : null;
      if (reason != null) {
        ErrorLog.instance.trace(
          'sleep.start.floor_skipped',
          'start=${local.toIso8601String()} floor=${floor.toIso8601String()} '
              'rejected=${reason != 'trim_outside_start_hours'} reason=$reason',
        );
        // floor_at_or_after_end / trim_below_minimum mean the candidate is
        // not a night at all. trim_outside_start_hours means only the
        // *trim* landed somewhere nonsensical (e.g. a brief morning
        // awakening) — the already start-bracket-checked raw candidate is
        // still a real night, so fall back to it instead of dropping it.
        if (reason != 'trim_outside_start_hours') continue;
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

SleepWindow? _findPreferredWindow(
  List<ScreenEvent> events,
  SleepWindowPreference preference,
) {
  SleepWindow? best;
  SleepWindow? original;
  DateTime? evidence;
  DateTime? rejectedStart;
  String? reason;
  for (final (window: candidate, :awakeSince) in _rawSegments(
    events,
    includeInteractions: true,
  )) {
    final bounds = preference.boundsFor(candidate.start);
    final clipped = _clipWindow(candidate, bounds.floor, bounds.ceiling);
    if (clipped == null) continue;

    if (clipped.duration < _minSleepDuration) {
      if (best != null &&
          awakeSince == best.end &&
          candidate.start.isAfter(bounds.floor)) {
        evidence = awakeSince;
        rejectedStart = candidate.start;
        reason = 'late_start_below_minimum';
      }
      continue;
    }

    var chosen = clipped;
    var candidateEvidence = awakeSince;
    DateTime? candidateRejectedStart;
    var candidateReason = awakeSince == null
        ? 'gap_inside_window'
        : 'awake_stretch_split';
    if (candidate.start.isBefore(bounds.floor)) {
      candidateReason = 'no_usage_after_floor';
      for (var i = 1; i < candidate.segments.length; i++) {
        final resumed = candidate.segments[i].start;
        final awake = candidate.segments[i - 1].end;
        if (resumed.isBefore(bounds.floor) || !resumed.isBefore(clipped.end)) {
          continue;
        }
        candidateEvidence = awake;
        if (clipped.end.difference(resumed) < _minSleepDuration) {
          candidateRejectedStart = resumed;
          candidateReason = 'late_start_below_minimum';
        } else {
          chosen = _clipWindow(candidate, resumed, clipped.end)!;
          candidateReason = 'screen_off_after_usage';
        }
        break;
      }
    }

    if (best == null || chosen.duration > best.duration) {
      best = chosen;
      original = candidate;
      evidence = candidateEvidence;
      rejectedStart = candidateRejectedStart;
      reason = candidateReason;
    }
  }

  if (best == null || original == null) return null;
  final trimmed = best.start.isAfter(original.start);
  ErrorLog.instance.trace(
    trimmed ? 'sleep.start.trim' : 'sleep.start.keep',
    'original_start=${original.start.toLocal().toIso8601String()} '
    '${trimmed ? 'trimmed_start' : 'start'}=${best.start.toLocal().toIso8601String()} '
    'evidence=${evidence?.toLocal().toIso8601String() ?? 'none'} '
    '${rejectedStart == null ? '' : 'rejected_start=${rejectedStart.toLocal().toIso8601String()} '}'
    'reason=$reason',
  );
  _traceEndTrim(original, best.end);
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
  _traceEndTrim(window, end);
  return _clipWindow(window, start, end);
}

void _traceEndTrim(SleepWindow window, DateTime end) {
  if (!end.isAtSameMomentAs(window.end)) {
    ErrorLog.instance.trace(
      'sleep.end.trim',
      'original_end=${window.end.toLocal().toIso8601String()} '
          'trimmed_end=${end.toLocal().toIso8601String()}',
    );
  }
}

SleepWindow? _clipWindow(SleepWindow window, DateTime floor, DateTime ceiling) {
  final start = window.start.isBefore(floor) ? floor : window.start;
  final end = window.end.isAfter(ceiling) ? ceiling : window.end;
  if (!start.isBefore(end)) return null;
  if (start == window.start && end == window.end) return window;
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
