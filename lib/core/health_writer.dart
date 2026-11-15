import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _deniedPrefsKey = 'health_write_permission_denied';

/// Writes recorded nights to Health Connect, requesting the WRITE_SLEEP
/// permission (via the native side) the first time a write is attempted.
class HealthWriter {
  const HealthWriter({this._channel = const MethodChannel('sheket/health')});

  final MethodChannel _channel;

  /// Writes [start]..[end] as a sleep session. Returns true on success.
  /// If the user denies the Health Connect permission, records that so
  /// [isWriteDenied] can surface it in settings, and returns false.
  Future<bool> writeNight({required DateTime start, required DateTime end}) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await _channel.invokeMethod<Object?>('writeNights', {
        'nights': [
          {
            'startMs': start.toUtc().millisecondsSinceEpoch,
            'endMs': end.toUtc().millisecondsSinceEpoch,
          },
        ],
      });
      await prefs.setBool(_deniedPrefsKey, false);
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
}
