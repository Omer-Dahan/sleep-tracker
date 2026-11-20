import 'dart:math';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Source of screen/keyguard events used to infer sleep windows.
abstract class UsageSource {
  Future<bool> hasPermission();

  Future<void> openPermissionSettings();

  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end);
}

/// Talks to the native `sheket/usage` MethodChannel backed by Android's
/// UsageStatsManager.
class PlatformUsageSource implements UsageSource {
  PlatformUsageSource() : _channel = const MethodChannel('sheket/usage');

  final MethodChannel _channel;

  static const _reminderActionsKey = 'reminder_action_times';

  static Future<void> recordReminderAction(DateTime at) async {
    final prefs = SharedPreferencesAsync();
    final actions = await prefs.getStringList(_reminderActionsKey);
    final cutoff = at.subtract(const Duration(days: 31)).millisecondsSinceEpoch;
    await prefs.setStringList(_reminderActionsKey, [
      for (final value in actions ?? <String>[])
        if ((int.tryParse(value) ?? 0) >= cutoff) value,
      '${at.millisecondsSinceEpoch}',
    ]);
  }

  @override
  Future<bool> hasPermission() async {
    final granted = await _channel.invokeMethod<bool>('hasPermission');
    return granted ?? false;
  }

  @override
  Future<void> openPermissionSettings() async {
    await _channel.invokeMethod<void>('openSettings');
  }

  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async {
    final raw = await _channel.invokeMethod<List<Object?>>('queryEvents', {
      'startMs': start.millisecondsSinceEpoch,
      'endMs': end.millisecondsSinceEpoch,
    });
    if (raw == null) return const [];
    final prefs = SharedPreferencesAsync();
    final actions = await prefs.getStringList(_reminderActionsKey);
    return [
      for (final entry in raw)
        ScreenEvent.fromWire(entry! as Map<Object?, Object?>),
      for (final value in actions ?? <String>[])
        if (int.tryParse(value) case final int millis
            when millis >= start.millisecondsSinceEpoch &&
                millis < end.millisecondsSinceEpoch)
          ScreenEvent(
            type: ScreenEventType.userInteraction,
            timestamp: DateTime.fromMillisecondsSinceEpoch(millis),
          ),
    ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  }
}

/// In-memory stand-in for [PlatformUsageSource], seeded with a realistic
/// week of sleep/wake screen events. Useful for development and tests, where
/// the real usage-access permission isn't available.
class FakeUsageSource implements UsageSource {
  FakeUsageSource({Random? random}) : _events = _seedWeek(random ?? Random(7));

  final List<ScreenEvent> _events;
  bool _permissionGranted = true;

  @override
  Future<bool> hasPermission() async => _permissionGranted;

  @override
  Future<void> openPermissionSettings() async {
    _permissionGranted = true;
  }

  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async {
    return _events
        .where((event) => !event.timestamp.isBefore(start) && event.timestamp.isBefore(end))
        .toList();
  }

  static List<ScreenEvent> _seedWeek(Random random) {
    final events = <ScreenEvent>[];
    final today = DateTime.now();
    final startOfWeek = DateTime(today.year, today.month, today.day).subtract(const Duration(days: 6));

    for (var day = 0; day < 7; day++) {
      final date = startOfWeek.add(Duration(days: day));
      final bedtime = DateTime(date.year, date.month, date.day, 22 + random.nextInt(2), random.nextInt(60));
      final sleepDuration = Duration(hours: 6 + random.nextInt(3), minutes: random.nextInt(60));
      final wakeTime = bedtime.add(sleepDuration);

      events.add(ScreenEvent(type: ScreenEventType.keyguardShown, timestamp: bedtime));
      events.add(ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: bedtime));

      // A couple of overnight phone checks, mimicking real usage.
      final overnightChecks = random.nextInt(2);
      for (var i = 0; i < overnightChecks; i++) {
        final checkStart = bedtime.add(Duration(minutes: 30 + random.nextInt(sleepDuration.inMinutes - 30)));
        final checkEnd = checkStart.add(Duration(minutes: 1 + random.nextInt(4)));
        events.add(ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: checkStart));
        events.add(ScreenEvent(type: ScreenEventType.keyguardHidden, timestamp: checkStart));
        events.add(ScreenEvent(type: ScreenEventType.keyguardShown, timestamp: checkEnd));
        events.add(ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: checkEnd));
      }

      events.add(ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: wakeTime));
      events.add(ScreenEvent(type: ScreenEventType.keyguardHidden, timestamp: wakeTime));
    }

    events.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return events;
  }
}
