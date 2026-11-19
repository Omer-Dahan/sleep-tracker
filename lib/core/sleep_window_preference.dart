import 'package:shared_preferences/shared_preferences.dart';

class SleepWindowPreference {
  const SleepWindowPreference({
    required this.startMinute,
    required this.endMinute,
  });

  static const key = 'sleep_window_minutes';
  static const _minutesPerDay = 24 * 60;
  static const _noon = 12 * 60;

  final int startMinute;
  final int endMinute;

  // Detection groups events from local noon to the following noon.
  int get _startOnNightAxis =>
      startMinute < _noon ? startMinute + _minutesPerDay : startMinute;
  int get _endOnNightAxis =>
      endMinute <= _noon ? endMinute + _minutesPerDay : endMinute;

  bool get isValid =>
      startMinute >= 0 &&
      startMinute < _minutesPerDay &&
      endMinute >= 0 &&
      endMinute < _minutesPerDay &&
      startMinute != endMinute &&
      _startOnNightAxis < _endOnNightAxis;

  static SleepWindowPreference? read(SharedPreferences prefs) {
    final values = prefs.getStringList(key);
    if (values == null || values.length != 2) return null;
    final start = int.tryParse(values[0]);
    final end = int.tryParse(values[1]);
    if (start == null || end == null) return null;
    final window = SleepWindowPreference(startMinute: start, endMinute: end);
    return window.isValid ? window : null;
  }

  Future<bool> save(SharedPreferences prefs) async {
    if (!isValid) return false;
    return prefs.setStringList(key, ['$startMinute', '$endMinute']);
  }

  ({DateTime floor, DateTime ceiling}) boundsFor(DateTime nightStart) {
    final local = nightStart.toLocal();
    final day = local.day - (local.hour < 12 ? 1 : 0);
    DateTime at(int minute) => DateTime(
      local.year,
      local.month,
      day + minute ~/ _minutesPerDay,
      (minute % _minutesPerDay) ~/ 60,
      minute % 60,
    );
    return (floor: at(_startOnNightAxis), ceiling: at(_endOnNightAxis));
  }
}
