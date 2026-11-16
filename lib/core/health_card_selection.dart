import '../data/night_repository.dart';

/// A health suggestion card that can be shown on the Today screen,
/// derived purely from the user's own recorded nights.
enum HealthCard { fixedWakeTime, eveningAnchor, caffeineCutoff, eveningLight, keepRhythm }

/// Minimum duration below which a night is considered short (7h is the
/// lower bound of the Watson 2015 consensus recommendation for adults).
const Duration _shortNightThreshold = Duration(hours: 7);

/// Spread (in minutes) of bedtimes across a week beyond which bedtime is
/// considered unstable.
const int _unstableBedtimeSpreadMinutes = 90;

/// Number of awakenings at or above which a night is considered fragmented.
const int _manyAwakeningsThreshold = 3;

/// Minimum number of nights of history required to judge weekly patterns.
const int _minNightsForHistory = 3;

/// Local minutes of day for [startUtc], shifted by +24h when before noon,
/// so bedtimes either side of midnight compare on a single continuous axis.
int bedtimeMinutesOnNightAxis(DateTime startUtc) {
  const minutesPerDay = 24 * 60;
  const noon = 12 * 60;
  final local = startUtc.toLocal();
  final minutesOfDay = local.hour * 60 + local.minute;
  return minutesOfDay < noon ? minutesOfDay + minutesPerDay : minutesOfDay;
}

/// Whether [week] has enough nights on record to judge weekly patterns.
bool hasEnoughHistory(List<Night> week) => week.length >= _minNightsForHistory;

/// Selects at most 2 health cards for [night], using [week] for patterns
/// that need history. Pure: does not read the clock.
List<HealthCard> selectHealthCards({required Night night, required List<Night> week}) {
  final cards = <HealthCard>[];

  if (night.duration < _shortNightThreshold) {
    cards.add(HealthCard.fixedWakeTime);
  }

  if (cards.length < 2 && hasEnoughHistory(week)) {
    final bedtimes = week.map((n) => bedtimeMinutesOnNightAxis(n.startUtc));
    final spread = bedtimes.reduce((a, b) => a > b ? a : b) - bedtimes.reduce((a, b) => a < b ? a : b);
    if (spread > _unstableBedtimeSpreadMinutes) {
      cards.add(HealthCard.eveningAnchor);
    }
  }

  if (cards.length < 2 && night.awakenings >= _manyAwakeningsThreshold) {
    cards.add(HealthCard.caffeineCutoff);
    if (cards.length < 2) cards.add(HealthCard.eveningLight);
  }

  if (cards.isEmpty && hasEnoughHistory(week)) {
    cards.add(HealthCard.keepRhythm);
  }

  return cards;
}
