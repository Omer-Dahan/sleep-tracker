import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/night_repository.dart';

const _deniedPrefsKey = 'health_write_permission_denied';
const _enabledPrefsKey = 'health_write_enabled';
const _lastSyncedPrefsKey = 'health_write_last_synced_ms';

/// The typed outcome of a Health Connect permission request or write, so the
/// UI can show the right explanation instead of a bare success/failure bool.
enum HealthWriteOutcome {
  success,
  permissionDenied,
  cancelled,
  unavailable,
  missingOrOutdated,
  noPermissionScreen,
  writeFailed,
}

/// Writes recorded nights to Health Connect. Nothing is written, and the
/// WRITE_SLEEP permission is never requested, until the user opts in via
/// [setEnabled].
class HealthWriter {
  const HealthWriter({this._channel = const MethodChannel('sheket/health')});

  final MethodChannel _channel;

  /// Requests the WRITE_SLEEP permission (via the native side) without
  /// writing any real data, so the caller can learn the outcome of the
  /// permission flow alone before scheduling the actual backfill.
  Future<HealthWriteOutcome> requestPermission() => _invoke(const []);

  /// Writes [nights] as sleep sessions, requesting the WRITE_SLEEP
  /// permission (via the native side) if it hasn't been granted yet. Does
  /// nothing (and reports success) if [nights] is empty.
  Future<HealthWriteOutcome> writeNights(List<Night> nights) {
    if (nights.isEmpty) return Future.value(HealthWriteOutcome.success);
    return _invoke(nights);
  }

  Future<HealthWriteOutcome> _invoke(List<Night> nights) async {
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
      if (nights.isNotEmpty) {
        final latest = nights.map((n) => n.startUtc).reduce((a, b) => a.isAfter(b) ? a : b);
        final previous = prefs.getInt(_lastSyncedPrefsKey);
        final latestMs = latest.toUtc().millisecondsSinceEpoch;
        if (previous == null || latestMs > previous) {
          await prefs.setInt(_lastSyncedPrefsKey, latestMs);
        }
      }
      return HealthWriteOutcome.success;
    } on PlatformException catch (e) {
      switch (e.code) {
        case 'permission_denied':
          await prefs.setBool(_deniedPrefsKey, true);
          return HealthWriteOutcome.permissionDenied;
        case 'cancelled':
          return HealthWriteOutcome.cancelled;
        case 'unavailable':
          return HealthWriteOutcome.unavailable;
        case 'hc_missing':
        case 'hc_update_required':
          return HealthWriteOutcome.missingOrOutdated;
        case 'hc_no_permission_screen':
          return HealthWriteOutcome.noPermissionScreen;
        default:
          return HealthWriteOutcome.writeFailed;
      }
    }
  }

  /// Opens the Play Store listing for Health Connect, so the user can
  /// install or update it without leaving the app.
  Future<void> openHealthConnectStore() => _channel.invokeMethod<void>('openHealthConnectStore');

  /// The raw Health Connect SDK status, whether its provider package is
  /// installed, and the Android SDK level, straight from the native side,
  /// for on-device diagnostics only. Null if the native call fails.
  Future<Map<Object?, Object?>?> rawDiagnostics() async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>('healthConnectStatus');
    } on PlatformException {
      return null;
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
