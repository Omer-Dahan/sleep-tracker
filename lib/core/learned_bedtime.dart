const bedtimeLookbackDays = 14;
const minNightsForBedtime = 3;

/// Averages local bedtimes on a noon-to-noon axis so midnight does not
/// separate bedtimes such as 23:30 and 00:30.
Duration? averageBedtime(Iterable<DateTime> starts) {
  var count = 0;
  var totalMinutes = 0;
  const minutesPerDay = 24 * 60;
  for (final start in starts) {
    final local = start.toLocal();
    final minutes = local.hour * 60 + local.minute;
    totalMinutes += minutes < 12 * 60 ? minutes + minutesPerDay : minutes;
    count++;
  }
  if (count < minNightsForBedtime) return null;
  return Duration(minutes: (totalMinutes / count).round() % minutesPerDay);
}
