import '../data/night_repository.dart';

/// A health suggestion card that can be shown on the Today screen,
/// derived purely from the user's own recorded nights.
enum HealthCard {
  fixedWakeTime,
  eveningAnchor,
  caffeineCutoff,
  eveningLight,
  keepRhythm,
  napLength,
  roomTemperature,
  alcohol,
  screens,
  exerciseTiming,
}

/// Minimum duration below which a night is considered short (7h is the
/// lower bound of the Watson 2015 consensus recommendation for adults).
const Duration _shortNightThreshold = Duration(hours: 7);

/// Spread (in minutes) of bedtimes across a week beyond which bedtime is
/// considered unstable.
const int _unstableBedtimeSpreadMinutes = 90;

/// Number of awakenings at or above which a night is considered fragmented.
const int _manyAwakeningsThreshold = 3;

/// Number of awakenings at or above which a night is considered severely
/// fragmented, beyond the ordinary [_manyAwakeningsThreshold] case.
const int _severeAwakeningsThreshold = 6;

/// Minimum number of nights of history required to judge weekly patterns.
const int _minNightsForHistory = 3;

/// Maximum number of health cards shown for a single night.
const int _maxCards = 4;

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

/// Selects at most [_maxCards] health cards for [night], using [week] for
/// patterns that need history. Pure: does not read the clock.
List<HealthCard> selectHealthCards({required Night night, required List<Night> week}) {
  final cards = <HealthCard>[];
  var unstableBedtime = false;

  if (night.duration < _shortNightThreshold) {
    cards.add(HealthCard.fixedWakeTime);
  }

  if (cards.length < 2 && hasEnoughHistory(week)) {
    final bedtimes = week.map((n) => bedtimeMinutesOnNightAxis(n.startUtc));
    final spread = bedtimes.reduce((a, b) => a > b ? a : b) - bedtimes.reduce((a, b) => a < b ? a : b);
    if (spread > _unstableBedtimeSpreadMinutes) {
      cards.add(HealthCard.eveningAnchor);
      unstableBedtime = true;
    }
  }

  if (cards.length < 2 && night.awakenings >= _manyAwakeningsThreshold) {
    cards.add(HealthCard.caffeineCutoff);
    if (cards.length < 2) cards.add(HealthCard.eveningLight);
  }

  if (cards.isEmpty && hasEnoughHistory(week)) {
    cards.add(HealthCard.keepRhythm);
  }

  if (cards.length < _maxCards && hasEnoughHistory(week)) {
    final shortNights = week.where((n) => n.duration < _shortNightThreshold).length;
    if (shortNights > week.length / 2) {
      cards.add(HealthCard.napLength);
    }
  }

  if (cards.length < _maxCards && hasEnoughHistory(week)) {
    final totalAwakenings = week.fold<int>(0, (sum, n) => sum + n.awakenings);
    if (totalAwakenings / week.length >= _manyAwakeningsThreshold) {
      cards.add(HealthCard.roomTemperature);
    }
  }

  if (cards.length < _maxCards && unstableBedtime && night.awakenings >= 2) {
    cards.add(HealthCard.alcohol);
  }

  if (night.awakenings >= _severeAwakeningsThreshold) {
    if (cards.length < _maxCards) cards.add(HealthCard.screens);
    if (cards.length < _maxCards) cards.add(HealthCard.exerciseTiming);
  }

  return cards;
}
