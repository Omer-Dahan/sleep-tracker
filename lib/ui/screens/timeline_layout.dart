import '../../data/night_repository.dart';

/// Fraction of [time] within [rangeStart, rangeEnd], clamped to [0, 1].
double fractionOfTime(DateTime time, DateTime rangeStart, DateTime rangeEnd) {
  final total = rangeEnd.difference(rangeStart).inMilliseconds;
  if (total == 0) return 0;
  final offset = time.difference(rangeStart).inMilliseconds;
  return (offset / total).clamp(0.0, 1.0);
}

/// Inverse of [fractionOfTime]: the time at [fraction] within [rangeStart, rangeEnd].
DateTime timeAtFraction(
  double fraction,
  DateTime rangeStart,
  DateTime rangeEnd,
) {
  final clamped = fraction.clamp(0.0, 1.0);
  final totalMs = rangeEnd.difference(rangeStart).inMilliseconds;
  return rangeStart.add(Duration(milliseconds: (totalMs * clamped).round()));
}

/// The screen-on blocks for the night: the complement of the screen-off
/// [segments] within [rangeStart, rangeEnd]. For a single segment spanning
/// most of the range this yields one block before it and one after it, not
/// a single band across the whole range.
List<NightSegment> screenOnBlocksFor(
  List<NightSegment> segments,
  DateTime rangeStart,
  DateTime rangeEnd,
) {
  final sorted = [...segments]
    ..sort((a, b) => a.startUtc.compareTo(b.startUtc));
  final blocks = <NightSegment>[];
  var cursor = rangeStart;
  for (final segment in sorted) {
    if (segment.startUtc.isAfter(cursor)) {
      blocks.add(NightSegment(startUtc: cursor, endUtc: segment.startUtc));
    }
    if (segment.endUtc.isAfter(cursor)) cursor = segment.endUtc;
  }
  if (rangeEnd.isAfter(cursor)) {
    blocks.add(NightSegment(startUtc: cursor, endUtc: rangeEnd));
  }
  return blocks;
}
