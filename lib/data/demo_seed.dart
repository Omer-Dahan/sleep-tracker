import 'night_repository.dart';

/// Whether the app was built with `--dart-define=SEED_DEMO=true`.
const bool kSeedDemo = bool.fromEnvironment('SEED_DEMO');

/// Seeds [repository] with 21 nights of realistic demo data: bedtimes
/// between 22:40 and 00:20, wake times between 06:30 and 07:40, 0 to 3
/// awakenings per night, and one night split into two segments by a
/// 26 minute mid-night phone use. Does not touch the platform usage source.
Future<void> seedDemoData(NightRepository repository) async {
  final today = DateTime.now();
  final todayLocalDate = DateTime(today.year, today.month, today.day);

  // Deterministic pseudo-random spread across the 21 nights, kept within
  // the realistic bounds from the spec.
  const bedtimeOffsetsMin = [
    0, 15, 35, -10, 20, 5, 40, 10, -5, 25, 0, 30, 15, -10, 20, 35, 5, 10, 0, 25, 15,
  ];
  const wakeOffsetsMin = [
    0, 20, 10, 35, 5, 50, 15, 30, 0, 10, 25, 5, 40, 15, 0, 20, 10, 35, 5, 15, 0,
  ];
  const awakeningCounts = [
    0, 1, 2, 0, 1, 3, 0, 2, 1, 0, 1, 0, 2, 1, 3, 0, 1, 0, 2, 1, 0,
  ];

  for (var i = 0; i < 21; i++) {
    final nightDate = todayLocalDate.subtract(Duration(days: 21 - i));
    final bedtime = nightDate.add(Duration(hours: 22, minutes: 40 + bedtimeOffsetsMin[i]));
    final wake = nightDate
        .add(const Duration(days: 1))
        .add(Duration(hours: 6, minutes: 30 + wakeOffsetsMin[i]));

    final segments = <NightSegment>[];
    if (i == 10) {
      // One night split by a 26 minute mid-night phone use.
      final useStart = bedtime.add(const Duration(hours: 3));
      final useEnd = useStart.add(const Duration(minutes: 26));
      segments.add(NightSegment(startUtc: bedtime, endUtc: useStart));
      segments.add(NightSegment(startUtc: useEnd, endUtc: wake));
    } else {
      segments.add(NightSegment(startUtc: bedtime, endUtc: wake));
    }

    await repository.upsertNight(
      start: bedtime,
      end: wake,
      awakenings: awakeningCounts[i],
      segments: segments,
    );
  }
}
