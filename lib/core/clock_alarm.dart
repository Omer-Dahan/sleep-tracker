import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/night_repository.dart';
import 'error_log.dart';
import 'learned_bedtime.dart';
import 'models.dart';
import 'sleep_algorithm.dart';
import 'sleep_window_preference.dart';
import 'usage_source.dart';

typedef AlarmTarget = ({DateTime? time, String? reason});

AlarmTarget clockAlarmTarget({
  required DateTime start,
  required Duration target,
  required DateTime cap,
  required DateTime now,
}) {
  final end = start.add(target).toLocal();
  final wake = end.isAfter(cap) ? cap.toLocal() : end;
  final minute = wake.subtract(
    Duration(
      seconds: wake.second,
      milliseconds: wake.millisecond,
      microseconds: wake.microsecond,
    ),
  );
  return minute.isAfter(now)
      ? (time: minute, reason: null)
      : (time: null, reason: 'past');
}

class ClockAlarm extends ChangeNotifier {
  ClockAlarm(this.repository, this.usage, this.now);

  final NightRepository repository;
  final UsageSource usage;
  final DateTime Function() now;

  static const _channel = MethodChannel('com.omer.sheket/alarm');
  static const _timeout = Duration(seconds: 4);
  static const _label = 'שקט';
  static const targetMinutes = [420, 450, 480, 510, 540, 570, 600];

  bool enabled = true;
  int sleepMinutes = 480;
  int latestMinute = 9 * 60;
  bool ready = false;
  bool? capped;

  bool busy = false;
  bool _foreground = false;
  bool _disposed = false;
  bool _refreshOnResume = false;
  Timer? _wakeCheck;
  DateTime? time;
  String? mechanism;
  String? reason;

  void foreground(bool active) {
    if (_foreground == active) return;
    _foreground = active;
    if (active) {
      if (busy) {
        _refreshOnResume = true;
      } else {
        unawaited(refresh());
      }
    } else {
      _wakeCheck?.cancel();
      _wakeCheck = null;
    }
  }

  Future<Map<String, dynamic>> _call(
    String method, [
    Map<String, Object>? args,
  ]) async =>
      await _channel
          .invokeMapMethod<String, dynamic>(method, args)
          .timeout(_timeout) ??
      {};

  void _read(Map<String, dynamic> state) {
    final millis = state['time'] as int?;
    if (millis != time?.millisecondsSinceEpoch) capped = null;
    time = millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
    mechanism = state['mechanism'] as String?;
    reason = state['reason'] as String?;
  }

  Future<void> refresh({bool manual = false}) => _refresh(manual: manual);

  Future<void> update({bool? enabled, int? sleepMinutes, int? latestMinute}) =>
      _refresh(
        manual: enabled == true || time != null,
        enabled: enabled,
        sleepMinutes: sleepMinutes,
        latestMinute: latestMinute,
      );

  Future<void> _refresh({
    required bool manual,
    bool? enabled,
    int? sleepMinutes,
    int? latestMinute,
  }) async {
    if (_disposed) return _skip('disposed');
    if (busy) return _skip('busy');
    if (!_foreground) return _skip('background');
    _wakeCheck?.cancel();
    _wakeCheck = null;
    busy = true;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance().timeout(_timeout);
      this.enabled = prefs.getBool('clock_alarm_enabled') ?? true;
      final savedTarget = prefs.getInt('clock_alarm_sleep_minutes');
      this.sleepMinutes = targetMinutes.contains(savedTarget)
          ? savedTarget!
          : 480;
      final savedLatest = prefs.getInt('clock_alarm_latest_minute');
      this.latestMinute =
          savedLatest != null && savedLatest >= 0 && savedLatest < 1440
          ? savedLatest
          : 9 * 60;
      ready = true;
      if (enabled != null) {
        await prefs.setBool('clock_alarm_enabled', enabled).timeout(_timeout);
        this.enabled = enabled;
      }
      if (sleepMinutes != null) {
        await prefs
            .setInt('clock_alarm_sleep_minutes', sleepMinutes)
            .timeout(_timeout);
        this.sleepMinutes = sleepMinutes;
      }
      if (latestMinute != null) {
        await prefs
            .setInt('clock_alarm_latest_minute', latestMinute)
            .timeout(_timeout);
        this.latestMinute = latestMinute;
      }

      _read(await _call('clockAlarmState'));
      if (!this.enabled) {
        if (time != null && _foreground && !await _cancel()) {
          reason = 'cancel_failed';
        }
        return _skip(reason == 'cancel_failed' ? 'cancel_failed' : 'disabled');
      }
      final current = now().toLocal();
      final evening = current.hour >= 20 || current.hour < 2;
      if (!manual && !evening && time == null) {
        return _skip('outside_evening_window');
      }

      final window = SleepWindowPreference.read(prefs);
      final night = DateTime(
        current.year,
        current.month,
        current.day - (current.hour < 12 ? 1 : 0),
        12,
      );
      DateTime at(DateTime noon, int minute) => DateTime(
        noon.year,
        noon.month,
        noon.day + (minute < 720 ? 1 : 0),
        minute ~/ 60,
        minute % 60,
      );
      DateTime capFor(DateTime noon) => at(noon, this.latestMinute);
      final anchor = manual && !evening && !current.isBefore(capFor(night))
          ? DateTime(current.year, current.month, current.day, 12)
          : night;
      final cap = capFor(anchor);
      final learned = window == null
          ? averageBedtime(
              (await repository
                      .nightsSince(
                        current.subtract(
                          const Duration(days: bedtimeLookbackDays),
                        ),
                      )
                      .timeout(_timeout))
                  .map((night) => night.startUtc),
            )
          : null;
      final bedtime = window?.startMinute ?? learned?.inMinutes;
      final projected = bedtime == null ? null : at(anchor, bedtime);
      final events =
          anchor.isBefore(current) &&
              await usage.hasPermission().timeout(_timeout)
          ? await usage.queryEvents(anchor, current).timeout(_timeout)
          : <ScreenEvent>[];
      final eveningStart = at(anchor, 20 * 60);
      final floor = projected != null && projected.isBefore(eveningStart)
          ? projected
          : eveningStart;
      final segment = _screenSegment(events, floor);
      final woke = segment.screenOn;
      if (woke != null) {
        final end = woke.add(awakeningSplitThreshold);
        if (current.isAfter(end)) {
          final armed = time;
          if (armed != null &&
              !armed.isAfter(cap) &&
              _foreground &&
              !await _cancel()) {
            return _skip('cancel_failed');
          }
          if (!manual) {
            if (time == null) reason = 'night_ended';
            return _skip('night_ended');
          }
          final next = DateTime(anchor.year, anchor.month, anchor.day + 1, 12);
          if (bedtime == null) {
            reason = 'no_bedtime';
            return _skip('no_bedtime');
          }
          await _arm(at(next, bedtime), capFor(next));
          return;
        }
      }
      if (manual || evening) {
        final start = segment.start ?? projected;
        if (start == null) {
          reason = 'no_bedtime';
          _skip('no_bedtime');
        } else {
          await _arm(start, cap);
        }
      } else {
        _skip('outside_evening_window');
      }
      final armed = time;
      if (woke != null && armed != null && !armed.isAfter(cap) && _foreground) {
        final checkAt = woke.add(
          awakeningSplitThreshold + const Duration(seconds: 1),
        );
        _wakeCheck = Timer(checkAt.difference(now()), refresh);
      }
    } on TimeoutException {
      reason = 'timeout';
      _skip('timeout');
    } on PlatformException catch (error) {
      reason = 'unavailable';
      _skip('unavailable', detail: error.code);
    } on MissingPluginException {
      reason = 'unavailable';
      _skip('missing_plugin');
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
      if (_refreshOnResume) {
        _refreshOnResume = false;
        unawaited(refresh());
      }
    }
  }

  void _skip(String reason, {String? detail}) {
    ErrorLog.instance.trace(
      'alarm.arm_skipped',
      'reason=$reason${detail == null ? '' : ' detail=$detail'}',
    );
  }

  Future<void> _arm(DateTime start, DateTime cap) async {
    final duration = Duration(minutes: sleepMinutes);
    final target = clockAlarmTarget(
      start: start,
      target: duration,
      cap: cap,
      now: now(),
    );
    final wake = target.time;
    if (wake == null) {
      if (time != null && _foreground && !await _cancel()) {
        return _skip('cancel_failed');
      }
      reason = target.reason;
      return _skip(target.reason!);
    }
    if (wake == time) {
      capped = start.add(duration).isAfter(cap);
      return _skip('already_armed');
    }
    if (!_foreground) return _skip('background');
    if (time != null && !await _cancel()) return _skip('cancel_failed');
    if (!_foreground) return _skip('background');
    final result = await _call('armClockAlarm', {
      'hour': wake.hour,
      'minute': wake.minute,
      'label': _label,
      'time': wake.millisecondsSinceEpoch,
    });
    _read(result);
    if (time != wake) return _skip(reason ?? 'unavailable');
    capped = start.add(duration).isAfter(cap);
    ErrorLog.instance.trace(
      result['armed'] == true ? 'alarm.arm' : 'alarm.arm_requested',
      'local=$wake mechanism=$mechanism${reason == null ? '' : ' reason=$reason'}',
    );
  }

  Future<bool> _cancel() async {
    final wake = time!;
    final result = await _call('cancelClockAlarm', {
      'hour': wake.hour,
      'minute': wake.minute,
    });
    _read(result);
    return time == null;
  }

  @override
  void dispose() {
    _disposed = true;
    _foreground = false;
    _wakeCheck?.cancel();
    super.dispose();
  }
}

({DateTime? start, DateTime? screenOn}) _screenSegment(
  List<ScreenEvent> events,
  DateTime floor,
) {
  final ordered = [...events]
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  DateTime? start;
  DateTime? screenOn;
  for (final event in ordered) {
    final at = event.timestamp;
    if (event.type == ScreenEventType.deviceShutdown) {
      start = null;
      screenOn = null;
    } else if (event.type == ScreenEventType.screenNonInteractive &&
        !at.isBefore(floor)) {
      // Keep the first completed segment so a later screen-off cannot hide its end.
      if (screenOn != null &&
          at.difference(screenOn) > awakeningSplitThreshold) {
        break;
      }
      start ??= at;
      screenOn = null;
    } else if (event.type == ScreenEventType.screenInteractive &&
        start != null) {
      screenOn ??= at;
    }
  }
  return (start: start, screenOn: screenOn);
}
