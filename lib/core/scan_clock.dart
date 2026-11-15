import 'package:shared_preferences/shared_preferences.dart';

/// Tracks when the usage-stats scan last ran, so the UI can tell the user
/// when their sleep data was last refreshed.
class ScanClock {
  static const _prefsKey = 'lastScanAtMillis';

  static Future<void> record() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefsKey, DateTime.now().millisecondsSinceEpoch);
  }

  static Future<DateTime?> read() async {
    final prefs = await SharedPreferences.getInstance();
    final millis = prefs.getInt(_prefsKey);
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }
}
