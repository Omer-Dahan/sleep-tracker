import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sheket/core/clock_alarm.dart';
import 'package:sheket/core/sleep_window_preference.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const target = Duration(hours: 8);
  final cap = DateTime(2026, 11, 20, 9);

  test('23:15 sleep start targets 07:15 the following morning', () {
    final start = DateTime(2026, 11, 19, 23, 15);
    final result = clockAlarmTarget(
      start: start,
      target: target,
      cap: cap,
      now: start,
    );
    expect(result.time, DateTime(2026, 11, 20, 7, 15));
    expect(result.reason, isNull);
  });

  test('02:00 sleep start is capped at 09:00', () {
    final start = DateTime(2026, 11, 20, 2);
    final result = clockAlarmTarget(
      start: start,
      target: target,
      cap: cap,
      now: start,
    );
    expect(result.time, cap);
    expect(result.reason, isNull);
  });

  test('refuses a wake time that has already passed', () {
    final result = clockAlarmTarget(
      start: DateTime(2026, 11, 19, 23, 15),
      target: target,
      cap: cap,
      now: DateTime(2026, 11, 20, 7, 16),
    );
    expect(result.time, isNull);
    expect(result.reason, 'past');
  });

  test('pressing the same target twice dispatches one alarm', () async {
    SharedPreferences.setMockInitialValues({
      SleepWindowPreference.key: ['1395', '540'],
    });
    const channel = MethodChannel('com.omer.sheket/alarm');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var armCalls = 0;
    var state = <String, Object?>{'armed': false};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'armClockAlarm') {
        armCalls++;
        expect(call.arguments['hour'], 7);
        expect(call.arguments['minute'], 15);
        state = {
          'armed': true,
          'mechanism': 'system',
          'time': call.arguments['time'],
        };
      } else {
        expect(call.method, 'clockAlarmState');
      }
      return state;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final alarm = ClockAlarm(
      InMemoryNightRepository(),
      FakeUsageSource(),
      () => DateTime(2026, 11, 19, 15),
    );
    addTearDown(alarm.dispose);
    alarm.foreground(true);
    await Future<void>.delayed(Duration.zero);
    await alarm.refresh(manual: true);
    await alarm.refresh(manual: true);
    expect(alarm.time, DateTime(2026, 11, 20, 7, 15));
    expect(armCalls, 1);
  });
}
