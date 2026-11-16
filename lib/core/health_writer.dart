import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/night_repository.dart';

const _deniedPrefsKey = 'health_write_permission_denied';
const _enabledPrefsKey = 'health_write_enabled';
const _lastSyncedPrefsKey = 'health_write_last_synced_ms';

/// Writes recorded nights to Health Connect. Nothing is written, and the
/// WRITE_SLEEP permission is never requested, until the user opts in via
/// [setEnabled].
class HealthWriter {
  const HealthWriter({this._channel = const MethodChannel('sheket/health')});

  final MethodChannel _channel;

  /// Writes [nights] as sleep sessions, requesting the WRITE_SLEEP
  /// permission (via the native side) if it hasn't been granted yet.
  /// Returns true on success. If the user denies the permission, records
  /// that so [isWriteDenied] can surface it in settings, and returns false.
  Future<bool> writeNights(List<Night> nights) async {
    if (nights.isEmpty) return true;
    final prefs = await SharedPreferences.getInstance();
    try {
      await _channel.invokeMethod<Object?>('writeNights', {
        'nights': [
          for (final night in nights)
            {
              'startMs': night.startUtc.toUtc().millisecondsSinceEpoch,
              'endMs': night.endUtc.toUtc().millisecondsSinceEpoch,
            },
        ],
      });
      await prefs.setBool(_deniedPrefsKey, false);
      final latest = nights.map((n) => n.startUtc).reduce((a, b) => a.isAfter(b) ? a : b);
      final previous = prefs.getInt(_lastSyncedPrefsKey);
      final latestMs = latest.toUtc().millisecondsSinceEpoch;
      if (previous == null || latestMs > previous) {
        await prefs.setInt(_lastSyncedPrefsKey, latestMs);
      }
      return true;
    } on PlatformException catch (e) {
      if (e.code == 'permission_denied') {
        await prefs.setBool(_deniedPrefsKey, true);
      }
      return false;
    }
  }

  /// Whether the last write attempt was refused because the Health Connect
  /// permission was denied.
  static Future<bool> isWriteDenied() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_deniedPrefsKey) ?? false;
  }

  /// Whether the user has opted in to writing sleep data to Health Connect.
  /// Off by default.
  static Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_enabledPrefsKey) ?? false;
  }

  /// Records the user's opt-in choice.
  static Future<void> setEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledPrefsKey, value);
  }

  /// The start time of the most recent night successfully written, or null
  /// if none has been written yet. Used to find nights that still need to
  /// be synced.
  static Future<DateTime?> lastSyncedStart() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(_lastSyncedPrefsKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }
}
