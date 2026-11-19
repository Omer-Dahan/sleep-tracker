import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sheket/core/clock_alarm.dart';
import 'package:sheket/core/error_log.dart';
import 'package:sheket/core/models.dart';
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

  test('wake alarm traces arming and refusal decisions', () async {
    SharedPreferences.setMockInitialValues({
      SleepWindowPreference.key: ['1395', '540'],
    });
    const channel = MethodChannel('com.omer.sheket/alarm');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var armCalls = 0;
    String? nativeRefusal;
    var failState = false;
    var holdState = false;
    var current = DateTime(2026, 11, 19, 15);
    final usage = _AlarmUsage();
    void expectSkipped(String reason) => expect(
      ErrorLog.instance.lines.last,
      endsWith('alarm.arm_skipped reason=$reason'),
    );
    var state = <String, Object?>{'armed': false};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'armClockAlarm') {
        armCalls++;
        if (nativeRefusal != null) return {'reason': nativeRefusal};
        state = {
          'armed': true,
          'mechanism': 'system',
          'time': call.arguments['time'],
        };
      } else if (call.method == 'clockAlarmState') {
        if (failState) throw PlatformException(code: 'state_failed');
        if (holdState) await Future<void>.delayed(const Duration(seconds: 5));
      }
      return state;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final alarm = ClockAlarm(InMemoryNightRepository(), usage, () => current);
    await alarm.refresh();
    expectSkipped('background');

    alarm.foreground(true);
    await alarm.refresh();
    expectSkipped('busy');
    await Future<void>.delayed(Duration.zero);
    expectSkipped('outside_evening_window');

    for (final refusal in [
      'past',
      'unavailable',
      'exact_alarm_denied',
      'notifications_disabled',
    ]) {
      nativeRefusal = refusal;
      await alarm.refresh(manual: true);
      expectSkipped(refusal);
    }
    nativeRefusal = null;
    failState = true;
    await alarm.refresh(manual: true);
    expectSkipped('unavailable detail=state_failed');
    failState = false;

    await alarm.refresh(manual: true);
    expect(alarm.time, DateTime(2026, 11, 20, 7, 15));
    expect(ErrorLog.instance.lines.last, contains('alarm.arm local='));
    await alarm.refresh(manual: true);
    expectSkipped('already_armed');
    expect(armCalls, 5);

    await alarm.update(enabled: false);
    expectSkipped('cancel_failed');
    state = {};
    await alarm.refresh();
    expectSkipped('disabled');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('clock_alarm_enabled', true);
    await prefs.remove(SleepWindowPreference.key);
    await alarm.refresh(manual: true);
    expectSkipped('no_bedtime');

    current = DateTime(2026, 11, 19, 23);
    usage.events = [
      ScreenEvent(
        type: ScreenEventType.screenNonInteractive,
        timestamp: DateTime(2026, 11, 19, 20),
      ),
      ScreenEvent(
        type: ScreenEventType.screenInteractive,
        timestamp: DateTime(2026, 11, 19, 22),
      ),
    ];
    await alarm.refresh();
    expectSkipped('night_ended');

    usage.events = [];
    await prefs.setStringList(SleepWindowPreference.key, ['1395', '540']);
    await prefs.setInt('clock_alarm_latest_minute', 22 * 60);
    await alarm.refresh();
    expectSkipped('past');

    holdState = true;
    await alarm.refresh();
    expectSkipped('timeout');
    messenger.setMockMethodCallHandler(channel, null);
    await alarm.refresh();
    expectSkipped('missing_plugin');
    alarm.dispose();
    await alarm.refresh();
    expectSkipped('disposed');
  });
}

class _AlarmUsage extends FakeUsageSource {
  List<ScreenEvent> events = [];

  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async =>
      events;
}
