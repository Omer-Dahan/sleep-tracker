import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/error_log.dart';
import 'package:sheket/core/models.dart';
import 'package:sheket/core/reminder_planner.dart';
import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/core/sleep_window_preference.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';

const _channel = MethodChannel('dexterous.com/flutter/local_notifications');

List<MethodCall> _mockNotificationChannel({
  bool? notificationsGranted,
  bool? exactAlarmsGranted,
  bool? notificationsEnabled,
  bool? exactAlarmsEnabled,
}) {
  final calls = <MethodCall>[];
  final pending = <int, Map<dynamic, dynamic>>{};
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    _channel,
    (call) async {
      calls.add(call);
      switch (call.method) {
        case 'zonedSchedule':
          final args = call.arguments as Map;
          pending[args['id'] as int] = args;
          return null;
        case 'cancel':
          pending.remove(call.arguments['id']);
          return null;
        case 'pendingNotificationRequests':
          return pending.values.toList();
        case 'requestNotificationsPermission':
          return notificationsGranted ?? true;
        case 'requestExactAlarmsPermission':
          return exactAlarmsGranted ?? true;
        case 'areNotificationsEnabled':
          return notificationsEnabled ?? true;
        case 'canScheduleExactNotifications':
          return exactAlarmsEnabled ?? true;
        default:
          return null;
      }
    },
  );
  return calls;
}

const _alarmChannel = MethodChannel('sheket/reminder_alarms');

class _UsageSource extends FakeUsageSource {
  final events = <ScreenEvent>[];

  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async =>
      events
          .where(
            (event) =>
                !event.timestamp.isBefore(start) &&
                event.timestamp.isBefore(end),
          )
          .toList();
}

Future<InMemoryNightRepository> _repositoryWithNights(List<DateTime> bedtimes) async {
  final repository = InMemoryNightRepository();
  for (final bedtime in bedtimes) {
    await repository.upsertNight(
      start: bedtime,
      end: bedtime.add(const Duration(hours: 7)),
      awakenings: 0,
    );
  }
  return repository;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  AndroidFlutterLocalNotificationsPlugin.registerWith();

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<ReminderPlanner> makePlanner(
    NightRepository repository, {
    DateTime? now,
    UsageSource? usageSource,
    SensorSource? sensorSource,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    return ReminderPlanner(
      nightRepository: repository,
      notifications: FlutterLocalNotificationsPlugin(),
      prefs: prefs,
      clock: now == null ? null : () => now,
      usageSource: usageSource,
      sensorSource: sensorSource,
    );
  }

  test('an identical pending evening reminder is left in place', () async {
    final calls = _mockNotificationChannel();
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final now = DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 11, 35);
    final repository = InMemoryNightRepository();
    final planner = await makePlanner(repository, now: now);
    await planner.scheduleEvening();

    final nextPlanner = await makePlanner(repository, now: now);
    await nextPlanner.scheduleEvening();

    expect(calls.where((call) => call.method == 'zonedSchedule'), hasLength(1));
    expect(calls.where((call) => call.method == 'cancel'), isEmpty);
    expect(
      ErrorLog.instance.lines.last,
      endsWith('reminder.schedule_skipped id=1001 reason=already_pending'),
    );

    await const SleepWindowPreference(startMinute: 1380, endMinute: 420)
        .save(await SharedPreferences.getInstance());
    await nextPlanner.scheduleEvening();
    expect(calls.where((call) => call.method == 'zonedSchedule'), hasLength(2));
  });

  group('learnedBedtime', () {
    test('falls back when fewer than 3 nights are on record', () async {
      _mockNotificationChannel();
      final today = DateTime.now();
      final repository = await _repositoryWithNights([
        DateTime(today.year, today.month, today.day, 23, 0),
      ]);
      final planner = await makePlanner(repository);

      expect(await planner.learnedBedtime(), ReminderPlanner.fallbackBedtime);
    });

    test('averages the bedtime of recent nights once there are enough', () async {
      _mockNotificationChannel();
      final today = DateTime.now();
      final repository = await _repositoryWithNights([
        DateTime(today.year, today.month, today.day - 2, 23, 0),
        DateTime(today.year, today.month, today.day - 1, 23, 10),
        DateTime(today.year, today.month, today.day, 23, 20),
      ]);
      final planner = await makePlanner(repository);

      expect(await planner.learnedBedtime(), const Duration(hours: 23, minutes: 10));
    });

    test('averages across midnight using a circular mean, not a plain mean', () async {
      _mockNotificationChannel();
      final today = DateTime.now();
      // Spaced two days apart so each bedtime lands on its own noon-to-noon
      // sleep date instead of colliding with the previous night's.
      final repository = await _repositoryWithNights([
        DateTime(today.year, today.month, today.day - 6, 23, 30),
        DateTime(today.year, today.month, today.day - 4, 0, 30),
        DateTime(today.year, today.month, today.day - 2, 1, 30),
      ]);
      final planner = await makePlanner(repository);

      expect(await planner.learnedBedtime(), const Duration(hours: 0, minutes: 30));
    });
  });

  group('toggles', () {
    test('evening and morning reminders default to enabled', () async {
      _mockNotificationChannel();
      final planner = await makePlanner(InMemoryNightRepository());

      expect(planner.eveningEnabled, isTrue);
      expect(planner.morningEnabled, isTrue);
    });

    test('disabling the evening reminder cancels it instead of scheduling', () async {
      final calls = _mockNotificationChannel();
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.setEveningEnabled(false);

      expect(planner.eveningEnabled, isFalse);
      expect(calls.any((c) => c.method == 'zonedSchedule'), isFalse);
      expect(calls.where((c) => c.method == 'cancel').length, greaterThanOrEqualTo(1));
    });
  });

  group('scheduleEvening', () {
    test('uses the device offset when the platform timezone fails', () async {
      const channel = MethodChannel('flutter_timezone');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'timezone_unavailable');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final calls = _mockNotificationChannel();
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.scheduleEvening();

      final args = calls.singleWhere((call) => call.method == 'zonedSchedule').arguments as Map;
      expect(args['timeZoneName'], matches(r'^[+-]\d{2}:\d{2}$'));
      expect(args['scheduledDateTime'], endsWith('T22:15:00'));
      expect(
        ErrorLog.instance.lines.lastWhere((line) => line.contains('timezone_fallback')),
        endsWith('device_offset=${args['timeZoneName']}'),
      );
    });

    test('uses the saved start and wraps the reminder before midnight', () async {
      final calls = _mockNotificationChannel();
      final prefs = await SharedPreferences.getInstance();
      const window = SleepWindowPreference(startMinute: 15, endMinute: 7 * 60);
      expect(await window.save(prefs), isTrue);
      final planner = await makePlanner(InMemoryNightRepository());

      expect(await planner.eveningReminderTime, const Duration(hours: 23, minutes: 45));
      await planner.scheduleEvening();

      final schedule = calls.singleWhere((call) => call.method == 'zonedSchedule');
      final local = DateTime.parse(
        (schedule.arguments as Map)['scheduledDateTimeISO8601'] as String,
      ).toLocal();
      expect((local.hour, local.minute), (23, 45));
    });

    test('schedules at the learned bedtime minus the lead time', () async {
      final calls = _mockNotificationChannel();
      final today = DateTime.now();
      final repository = await _repositoryWithNights([
        DateTime(today.year, today.month, today.day - 2, 23, 0),
        DateTime(today.year, today.month, today.day - 1, 23, 0),
        DateTime(today.year, today.month, today.day, 23, 0),
      ]);
      final planner = await makePlanner(repository);

      await planner.scheduleEvening();

      final scheduleCall = calls.singleWhere((c) => c.method == 'zonedSchedule');
      final scheduledLocal = DateTime.parse(
        (scheduleCall.arguments as Map)['scheduledDateTimeISO8601'] as String,
      ).toLocal();
      expect(scheduledLocal.hour, 22);
      expect(scheduledLocal.minute, 30);
    });

    test('schedules at the circular-mean bedtime minus the lead time across midnight', () async {
      final calls = _mockNotificationChannel();
      final today = DateTime.now();
      // Spaced two days apart so each bedtime lands on its own noon-to-noon
      // sleep date instead of colliding with the previous night's.
      final repository = await _repositoryWithNights([
        DateTime(today.year, today.month, today.day - 6, 23, 30),
        DateTime(today.year, today.month, today.day - 4, 0, 30),
        DateTime(today.year, today.month, today.day - 2, 1, 30),
      ]);
      final planner = await makePlanner(repository);

      await planner.scheduleEvening();

      final scheduleCall = calls.singleWhere((c) => c.method == 'zonedSchedule');
      final scheduledLocal = DateTime.parse(
        (scheduleCall.arguments as Map)['scheduledDateTimeISO8601'] as String,
      ).toLocal();
      expect(scheduledLocal.hour, 0);
      expect(scheduledLocal.minute, 0);
    });

    test('falls back to the default bedtime minus the lead time with no history', () async {
      final calls = _mockNotificationChannel();
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.scheduleEvening();

      final scheduleCall = calls.singleWhere((c) => c.method == 'zonedSchedule');
      final scheduledLocal = DateTime.parse(
        (scheduleCall.arguments as Map)['scheduledDateTimeISO8601'] as String,
      ).toLocal();
      expect(scheduledLocal.hour, 22);
      expect(scheduledLocal.minute, 15);
    });
  });

  group('onFirstUnlock', () {
    test(
      'schedules the morning summary with the latest night duration',
      () async {
        final calls = _mockNotificationChannel();
        final repository = InMemoryNightRepository();
        final today = DateTime.now();
        final now = DateTime(today.year, today.month, today.day + 1, 8);
        final start = DateTime(today.year, today.month, today.day, 23);
        await repository.upsertNight(
          start: start,
          end: start.add(const Duration(hours: 7, minutes: 30)),
          awakenings: 2,
        );
        final planner = await makePlanner(repository, now: now);

        await planner.onFirstUnlock(now);

        final scheduleCall = calls.singleWhere(
          (c) => c.method == 'zonedSchedule',
        );
        final body = (scheduleCall.arguments as Map)['body'] as String;
        expect(body, contains('7 שעות'));
        expect(body, contains('מספר יקיצות: 2'));
      },
    );

    test('keeps the morning date through a toggle and schedules the next day', () async {
      final calls = _mockNotificationChannel();
      final now = DateTime.now();
      final firstMorning = DateTime(now.year, now.month, now.day + 1, 8);
      final nextMorning = DateTime(now.year, now.month, now.day + 2, 8);
      final repository = await _repositoryWithNights([
        DateTime(now.year, now.month, now.day, 23),
        DateTime(now.year, now.month, now.day + 1, 23),
      ]);
      final prefs = await SharedPreferences.getInstance();
      final planner = await makePlanner(repository, now: firstMorning);
      const dateKey = 'reminder_last_morning_date';
      await planner.onFirstUnlock(firstMorning);
      final scheduledDate = prefs.getString(dateKey);
      expect(scheduledDate, isNotNull);

      await planner.setMorningEnabled(false);
      expect(calls.last.method, 'cancel');
      expect(calls.last.arguments['id'], ReminderPlanner.morningNotificationId);
      expect(prefs.getString(dateKey), scheduledDate);
      await planner.setMorningEnabled(true);
      await planner.onFirstUnlock(firstMorning);
      expect(calls.where((call) => call.method == 'zonedSchedule'), hasLength(1));

      final nextDayPlanner = await makePlanner(repository, now: nextMorning);
      await nextDayPlanner.onFirstUnlock(nextMorning);
      expect(calls.where((call) => call.method == 'zonedSchedule'), hasLength(2));
    });

    test('does not schedule twice for the same calendar day', () async {
      final calls = _mockNotificationChannel();
      final repository = InMemoryNightRepository();
      final today = DateTime.now();
      final now = DateTime(today.year, today.month, today.day + 1, 8);
      final start = DateTime(today.year, today.month, today.day, 23);
      await repository.upsertNight(
        start: start,
        end: start.add(const Duration(hours: 7)),
        awakenings: 0,
      );
      final planner = await makePlanner(repository, now: now);

      await planner.onFirstUnlock(now);
      await planner.onFirstUnlock(now.add(const Duration(minutes: 5)));

      expect(calls.where((c) => c.method == 'zonedSchedule').length, 1);
    });
  });

  test(
    'a night from an earlier date cannot trigger a morning summary',
    () async {
      final calls = _mockNotificationChannel();
      final repository = await _repositoryWithNights([
        DateTime(2026, 11, 17, 23),
      ]);
      final now = DateTime(2026, 11, 19, 8);
      final planner = await makePlanner(repository, now: now);
      await planner.onFirstUnlock(now);
      expect(calls.where((call) => call.method == 'zonedSchedule'), isEmpty);
      expect(
        (await planner.status(morning: true)).state,
        ReminderState.waitingForNight,
      );
    },
  );

  test(
    'the notification snooze action cancels and schedules 15 minutes later',
    () async {
      final calls = _mockNotificationChannel();
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      final now = DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 23);
      final planner = await makePlanner(InMemoryNightRepository(), now: now);
      await planner.scheduleEvening();
      final schedule = calls.singleWhere(
        (call) => call.method == 'zonedSchedule',
      );
      final android = schedule.arguments['platformSpecifics'];
      expect(android['icon'], 'ic_notification');
      final action = (android['actions'] as List).single;
      expect(action['id'], ReminderPlanner.snoozeActionId);
      expect(action['title'], "עוד 15 דק'");
      expect(action['showsUserInterface'], false);

      final prefs = await SharedPreferences.getInstance();
      await const SleepWindowPreference(startMinute: 23 * 60, endMinute: 7 * 60).save(prefs);
      calls.clear();
      await planner.snoozeEvening();
      final cancel = calls.where((call) => call.method == 'cancel');
      expect(
        cancel.map((call) => call.arguments['id']),
        contains(ReminderPlanner.eveningNotificationId),
      );
      final snooze = calls.singleWhere(
        (call) =>
            call.method == 'zonedSchedule' &&
            call.arguments['id'] == ReminderPlanner.snoozeNotificationId,
      );
      final time = DateTime.parse(
        snooze.arguments['scheduledDateTimeISO8601'] as String,
      );
      expect(time.toLocal(), now.add(ReminderPlanner.snoozeDuration));
      expect(snooze.arguments['title'], ReminderCopy.snoozeTitle);
    },
  );

  test('a saved night ending at 07:10 schedules the summary for 07:30', () async {
    final calls = _mockNotificationChannel();
    final repository = InMemoryNightRepository();
    final day = DateTime.now().add(const Duration(days: 2));
    await repository.upsertNight(
      start: DateTime(day.year, day.month, day.day - 1, 23, 58),
      end: DateTime(day.year, day.month, day.day, 7, 10),
      awakenings: 1,
    );
    final planner = await makePlanner(repository, now: DateTime(day.year, day.month, day.day, 7, 15));
    await planner.rearmMorning();
    final args = calls.singleWhere((call) => call.method == 'zonedSchedule').arguments;
    expect(args['id'], 1002);
    expect(args['matchDateTimeComponents'], isNull);
    expect((await planner.status(morning: true)).time, DateTime(day.year, day.month, day.day, 7, 30));
  });

  test('opening at 10:28 shows the overdue summary once without exact alarms', () async {
    final calls = _mockNotificationChannel(exactAlarmsEnabled: false);
    final repository = InMemoryNightRepository();
    await repository.upsertNight(
      start: DateTime(2026, 11, 19, 23, 58),
      end: DateTime(2026, 11, 20, 7, 10),
      awakenings: 1,
    );
    final planner = await makePlanner(repository, now: DateTime(2026, 11, 20, 10, 28));
    await planner.rearmMorning();
    await planner.rearmMorning();
    final args = calls.singleWhere((call) => call.method == 'show').arguments;
    expect(args['id'], 1002);
    expect(args['title'], ReminderCopy.morningTitle);
    expect(args['body'], ReminderCopy.morningBody(const Duration(hours: 7, minutes: 12), 1));
    expect(calls.where((call) => call.method == 'zonedSchedule'), isEmpty);
  });

  test('detecting the night cancels the evening reminder and snooze', () async {
    final calls = _mockNotificationChannel();
    final repository = await _repositoryWithNights([DateTime(2026, 11, 19, 23)]);
    final planner = await makePlanner(repository, now: DateTime(2026, 11, 20, 2, 14));
    await planner.restoreEvening();
    expect(
      calls.where((call) => call.method == 'cancel').map((call) => call.arguments['id']),
      [1001, 1003],
    );
    for (final id in [1001, 1003]) {
      expect(ErrorLog.instance.lines, contains(endsWith('reminder.cancel id=$id reason=night_started')));
    }
  });

  test('a night ending before midnight defers its summary to the next morning bracket', () async {
    _mockNotificationChannel();
    final day = DateTime.now().add(const Duration(days: 2));
    final sleepDay = DateTime(day.year, day.month, day.day - 1);
    final repository = InMemoryNightRepository();
    final end = DateTime(sleepDay.year, sleepDay.month, sleepDay.day, 23, 58);
    await repository.upsertNight(
      start: DateTime(sleepDay.year, sleepDay.month, sleepDay.day, 22),
      end: end,
      awakenings: 0,
    );
    final now = DateTime(day.year, day.month, day.day, 0, 5);
    final planner = await makePlanner(repository, now: now);
    await planner.rearmMorning();

    final time = (await planner.status(morning: true)).time;
    final bracketStart = DateTime(day.year, day.month, day.day, 5);
    expect(time, bracketStart);
    final rawTarget = end.toUtc().add(const Duration(minutes: 20));
    expect(
      ErrorLog.instance.lines,
      contains(contains('reminder.morning_deferred from=$rawTarget to=$bracketStart')),
    );
  });

  test('a night ending just before the bracket is deferred to the bracket start', () async {
    _mockNotificationChannel();
    final day = DateTime.now().add(const Duration(days: 2));
    final sleepDay = DateTime(day.year, day.month, day.day - 1);
    final repository = InMemoryNightRepository();
    final end = DateTime(day.year, day.month, day.day, 4, 30);
    await repository.upsertNight(
      start: DateTime(sleepDay.year, sleepDay.month, sleepDay.day, 21),
      end: end,
      awakenings: 0,
    );
    final now = DateTime(day.year, day.month, day.day, 4, 35);
    final planner = await makePlanner(repository, now: now);
    await planner.rearmMorning();

    final time = (await planner.status(morning: true)).time;
    final bracketStart = DateTime(day.year, day.month, day.day, 5);
    expect(time, bracketStart);
    final rawTarget = end.toUtc().add(const Duration(minutes: 20));
    expect(
      ErrorLog.instance.lines,
      contains(contains('reminder.morning_deferred from=$rawTarget to=$bracketStart')),
    );
  });

  test('a snooze cannot land beyond the sleep window', () async {
    final calls = _mockNotificationChannel();
    final prefs = await SharedPreferences.getInstance();
    await const SleepWindowPreference(startMinute: 23 * 60, endMinute: 7 * 60).save(prefs);
    final planner = await makePlanner(InMemoryNightRepository(), now: DateTime(2026, 11, 20, 6, 50));
    await planner.snoozeEvening();
    expect(calls.where((call) => call.method == 'zonedSchedule'), isEmpty);
  });

  group('conditional reminders', () {
    final alarms = <int, int>{};
    late _UsageSource usage;
    late List<MethodCall> notifications;

    setUp(() {
      alarms.clear();
      usage = _UsageSource();
      notifications = _mockNotificationChannel();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_alarmChannel, (call) async {
            if (call.method == 'isInteractive') return true;
            final id = call.arguments['id'] as int;
            switch (call.method) {
              case 'schedule':
                alarms[id] = call.arguments['time'] as int;
                return alarms.length;
              case 'cancel':
                alarms.remove(id);
                return null;
              case 'time':
                return alarms[id];
              default:
                throw MissingPluginException(call.method);
            }
          });
    });

    test('a background night check detects wake and schedules the summary', () async {
      final day = DateTime.now().add(const Duration(days: 2));
      final sleep = DateTime(day.year, day.month, day.day - 1, 23, 58);
      final wake = DateTime(day.year, day.month, day.day, 7, 10);
      final now = wake.add(const Duration(minutes: 5));
      usage.events.addAll([
        ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: sleep),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: wake),
      ]);
      final repository = InMemoryNightRepository();
      final planner = await makePlanner(repository, now: now, usageSource: usage);

      await planner.deliverAlarm(ReminderPlanner.nightCheckId, now);

      final summary = notifications.singleWhere(
        (call) => call.method == 'zonedSchedule' &&
            call.arguments['id'] == ReminderPlanner.morningNotificationId,
      );
      expect(summary.arguments['title'], ReminderCopy.morningTitle);
      expect((await planner.status(morning: true)).time, wake.add(ReminderPlanner.morningDelay));
      expect(await repository.nightForSleepDate(sleep), isNotNull);
    });

    test('rearm uses observed unlock and requires its saved night', () async {
      final today = DateTime.now();
      final bedtime = DateTime(today.year, today.month, today.day + 1, 0, 48);
      final unlock = DateTime(bedtime.year, bedtime.month, bedtime.day, 7);
      usage.events.addAll([
        ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: bedtime),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: unlock),
      ]);
      final repository = InMemoryNightRepository();
      final planner = await makePlanner(
        repository,
        now: unlock.add(const Duration(minutes: 5)),
        usageSource: usage,
      );
      await planner.rearmMorning();
      const id = ReminderPlanner.morningNotificationId;
      Iterable<MethodCall> summaries() => notifications.where(
        (call) => call.method == 'zonedSchedule' && call.arguments['id'] == id,
      );

      expect(summaries(), isEmpty);
      expect(ErrorLog.instance.lines, contains(
        endsWith('reminder.schedule_skipped id=$id reason=no_night_for_unlock_day'),
      ));

      await repository.upsertNight(
        start: bedtime,
        end: unlock.add(const Duration(minutes: 10)),
        awakenings: 0,
      );
      await planner.rearmMorning();

      final scheduled = DateTime.parse(
        summaries().single.arguments['scheduledDateTimeISO8601'] as String,
      );
      expect(scheduled.toLocal(), unlock.add(ReminderPlanner.morningDelay));
      expect(ErrorLog.instance.lines, contains(contains('reminder.schedule id=$id ')));
    });

    test('a learned trim after 04:00 preserves and stores the early night', () async {
      final start = DateTime(2026, 11, 18, 23);
      final wake = DateTime(2026, 11, 19, 8);
      usage.events.addAll([
        ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: start),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: wake),
      ]);
      final repository = await _repositoryWithNights([
        DateTime(2026, 11, 15, 2),
        DateTime(2026, 11, 16, 2),
        DateTime(2026, 11, 17, 2),
      ]);
      // The learned floor is 01:00, but the first later screen-off is at 04:30.
      usage.events.insertAll(1, [
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: DateTime(2026, 11, 19, 4, 25)),
        ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: DateTime(2026, 11, 19, 4, 30)),
      ]);
      await repository.syncFromUsageSource(usage, lookbackDays: 1, now: wake);
      final night = await repository.nightForSleepDate(DateTime(2026, 11, 18, 12));
      expect(night?.startUtc, start.toUtc());
      expect(night?.endUtc, wake.toUtc());
      expect(ErrorLog.instance.lines, contains(endsWith('reason=trim_outside_start_hours')));
    });

    test('still awake uses the saved window and turns off cleanly', () async {
      final prefs = await SharedPreferences.getInstance();
      await const SleepWindowPreference(
        startMinute: 23 * 60,
        endMinute: 7 * 60,
      ).save(prefs);
      final now = DateTime(2026, 11, 19, 22);
      final planner = await makePlanner(
        InMemoryNightRepository(),
        now: now,
        usageSource: usage,
      );
      await planner.planStillAwake();
      const id = ReminderPlanner.stillAwakeNotificationId;
      expect(alarms[id], DateTime(2026, 11, 19, 23, 30).millisecondsSinceEpoch);
      expect(
        (await planner.status(kind: ReminderKind.stillAwake)).state,
        ReminderState.scheduled,
      );
      await planner.setEnabled(ReminderKind.stillAwake, false);
      expect(alarms, isNot(contains(id)));
      expect(
        notifications.any(
          (call) => call.method == 'cancel' && call.arguments['id'] == id,
        ),
        isTrue,
      );
    });

    test(
      'still awake does not schedule once a sleep segment has started',
      () async {
        final prefs = await SharedPreferences.getInstance();
        await const SleepWindowPreference(
          startMinute: 23 * 60,
          endMinute: 7 * 60,
        ).save(prefs);
        usage.events.add(
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: DateTime(2026, 11, 19, 23, 1),
          ),
        );
        final planner = await makePlanner(
          InMemoryNightRepository(),
          now: DateTime(2026, 11, 19, 23, 5),
          usageSource: usage,
        );
        await planner.planStillAwake();
        expect(
          alarms,
          isNot(contains(ReminderPlanner.stillAwakeNotificationId)),
        );
        expect(
          (await planner.status(kind: ReminderKind.stillAwake)).state,
          ReminderState.nightStarted,
        );
      },
    );

    test('still awake rechecks sleep at delivery', () async {
      final prefs = await SharedPreferences.getInstance();
      await const SleepWindowPreference(
        startMinute: 23 * 60,
        endMinute: 7 * 60,
      ).save(prefs);
      final at = DateTime(2026, 11, 19, 23, 30);
      final planner = await makePlanner(
        InMemoryNightRepository(),
        now: at,
        usageSource: usage,
      );
      const id = ReminderPlanner.stillAwakeNotificationId;
      usage.events.add(
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: DateTime(2026, 11, 19, 23, 10),
        ),
      );
      await planner.deliverAlarm(id, at);
      expect(notifications.where((call) => call.method == 'show'), isEmpty);
      usage.events.clear();
      await planner.deliverAlarm(id, at);
      expect(
        notifications
            .singleWhere((call) => call.method == 'show')
            .arguments['id'],
        id,
      );
    });

    test('missing night schedules at 11 and turns off cleanly', () async {
      final now = DateTime(2026, 11, 19, 8);
      final planner = await makePlanner(
        InMemoryNightRepository(),
        now: now,
        usageSource: usage,
      );
      await planner.planMissingNight();
      const id = ReminderPlanner.missingNightNotificationId;
      expect(alarms[id], DateTime(2026, 11, 19, 11).millisecondsSinceEpoch);
      expect(
        (await planner.status(kind: ReminderKind.missingNight)).state,
        ReminderState.scheduled,
      );
      await planner.setEnabled(ReminderKind.missingNight, false);
      expect(alarms, isNot(contains(id)));
      expect(
        notifications.any(
          (call) => call.method == 'cancel' && call.arguments['id'] == id,
        ),
        isTrue,
      );
    });

    test('a stale midday gap does not cancel the evening reminder', () async {
      usage.events.addAll([
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: DateTime(2026, 11, 19, 12, 3),
        ),
        ScreenEvent(
          type: ScreenEventType.screenInteractive,
          timestamp: DateTime(2026, 11, 19, 16),
        ),
      ]);
      final planner = await makePlanner(
        InMemoryNightRepository(),
        now: DateTime(2026, 11, 19, 21, 57),
        usageSource: usage,
      );
      await planner.scheduleEvening();
      expect(
        notifications.where(
          (call) =>
              call.method == 'cancel' &&
              call.arguments['id'] == ReminderPlanner.eveningNotificationId,
        ),
        isEmpty,
      );
      expect(
        ErrorLog.instance.lines,
        anyElement(
          allOf(
            contains('reminder.evening_kept'),
            contains('reason=window_before_floor'),
          ),
        ),
      );
    });

    test('a genuine night in progress cancels the evening reminder', () async {
      usage.events.add(
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: DateTime(2026, 11, 19, 23),
        ),
      );
      final planner = await makePlanner(
        InMemoryNightRepository(),
        now: DateTime(2026, 11, 20, 2),
        usageSource: usage,
      );
      await planner.scheduleEvening();
      expect(
        notifications.where(
          (call) =>
              call.method == 'cancel' &&
              call.arguments['id'] == ReminderPlanner.eveningNotificationId,
        ),
        isNotEmpty,
      );
    });

    test(
      'a screen-off window with a waking segment inside does not cancel the evening reminder',
      () async {
        usage.events.add(
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: DateTime(2026, 11, 19, 23),
          ),
        );
        final wakeStart = DateTime(2026, 11, 20, 0);
        final sensor = FakeSensorSource([
          SleepSegmentEvent(
            startUtc: DateTime(2026, 11, 19, 23).toUtc(),
            endUtc: wakeStart.toUtc(),
            status: 1,
          ),
          SleepSegmentEvent(
            startUtc: wakeStart.toUtc(),
            endUtc: wakeStart.add(const Duration(minutes: 20)).toUtc(),
            status: 2,
          ),
        ]);
        final planner = await makePlanner(
          InMemoryNightRepository(),
          now: DateTime(2026, 11, 20, 2),
          usageSource: usage,
          sensorSource: sensor,
        );
        await planner.scheduleEvening();
        expect(
          notifications.where(
            (call) =>
                call.method == 'cancel' &&
                call.arguments['id'] == ReminderPlanner.eveningNotificationId,
          ),
          isEmpty,
        );
        expect(
          ErrorLog.instance.lines,
          anyElement(
            allOf(
              contains('reminder.evening_kept'),
              contains('reason=motion_in_window'),
              contains('stretches=1'),
            ),
          ),
        );
      },
    );

    test(
      'the same window with no sensor events at all still cancels the evening reminder',
      () async {
        usage.events.add(
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: DateTime(2026, 11, 19, 23),
          ),
        );
        final planner = await makePlanner(
          InMemoryNightRepository(),
          now: DateTime(2026, 11, 20, 2),
          usageSource: usage,
          sensorSource: FakeSensorSource([]),
        );
        await planner.scheduleEvening();
        expect(
          notifications.where(
            (call) =>
                call.method == 'cancel' &&
                call.arguments['id'] == ReminderPlanner.eveningNotificationId,
          ),
          isNotEmpty,
        );
      },
    );

    test(
      'a stored night starting midday does not cancel the evening reminder',
      () async {
        final repository = await _repositoryWithNights([
          DateTime(2026, 11, 20, 12, 3),
        ]);
        final planner = await makePlanner(
          repository,
          now: DateTime(2026, 11, 20, 21, 57),
        );
        await planner.scheduleEvening();
        expect(
          notifications.where(
            (call) =>
                call.method == 'cancel' &&
                call.arguments['id'] == ReminderPlanner.eveningNotificationId,
          ),
          isEmpty,
        );
        expect(
          ErrorLog.instance.lines,
          anyElement(
            allOf(
              contains('reminder.evening_kept'),
              contains('reason=stored_night_outside_bracket'),
            ),
          ),
        );
      },
    );

    test('a window that ended hours ago does not cancel the evening reminder', () async {
      usage.events.addAll([
        ScreenEvent(
          type: ScreenEventType.screenNonInteractive,
          timestamp: DateTime(2026, 11, 19, 23),
        ),
        ScreenEvent(
          type: ScreenEventType.screenInteractive,
          timestamp: DateTime(2026, 11, 20, 2),
        ),
      ]);
      final planner = await makePlanner(
        InMemoryNightRepository(),
        now: DateTime(2026, 11, 20, 5),
        usageSource: usage,
      );
      await planner.scheduleEvening();
      expect(
        notifications.where(
          (call) =>
              call.method == 'cancel' &&
              call.arguments['id'] == ReminderPlanner.eveningNotificationId,
        ),
        isEmpty,
      );
      expect(
        ErrorLog.instance.lines,
        anyElement(
          allOf(
            contains('reminder.evening_kept'),
            contains('reason=window_ended_earlier'),
          ),
        ),
      );
    });

    test(
      'a screen-off stretch starting two minutes before 23:30 keeps the evening reminder scheduled',
      () async {
        usage.events.add(
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: DateTime(2026, 11, 19, 23, 28),
          ),
        );
        final planner = await makePlanner(
          InMemoryNightRepository(),
          now: DateTime(2026, 11, 19, 23, 30),
          usageSource: usage,
        );
        await planner.scheduleEvening();
        expect(
          notifications.where(
            (call) =>
                call.method == 'cancel' &&
                call.arguments['id'] == ReminderPlanner.eveningNotificationId,
          ),
          isEmpty,
        );
        expect(
          ErrorLog.instance.lines,
          anyElement(
            allOf(
              contains('reminder.evening_kept'),
              contains('reason=window_too_young'),
            ),
          ),
        );
      },
    );

    test(
      'the same screen-off stretch 40 minutes old cancels the evening reminder',
      () async {
        usage.events.add(
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: DateTime(2026, 11, 19, 23, 28),
          ),
        );
        final planner = await makePlanner(
          InMemoryNightRepository(),
          now: DateTime(2026, 11, 20, 0, 8),
          usageSource: usage,
        );
        await planner.scheduleEvening();
        expect(
          notifications.where(
            (call) =>
                call.method == 'cancel' &&
                call.arguments['id'] == ReminderPlanner.eveningNotificationId,
          ),
          isNotEmpty,
        );
      },
    );

    test(
      'a window that closed 40 minutes ago does not cancel the evening reminder',
      () async {
        usage.events.addAll([
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: DateTime(2026, 11, 19, 23),
          ),
          ScreenEvent(
            type: ScreenEventType.screenInteractive,
            timestamp: DateTime(2026, 11, 19, 23, 30),
          ),
        ]);
        final planner = await makePlanner(
          InMemoryNightRepository(),
          now: DateTime(2026, 11, 20, 0, 10),
          usageSource: usage,
        );
        await planner.scheduleEvening();
        expect(
          notifications.where(
            (call) =>
                call.method == 'cancel' &&
                call.arguments['id'] == ReminderPlanner.eveningNotificationId,
          ),
          isEmpty,
        );
        expect(
          ErrorLog.instance.lines,
          anyElement(
            allOf(
              contains('reminder.evening_kept'),
              contains('reason=window_ended_earlier'),
            ),
          ),
        );
      },
    );

    test(
      'a reminder due in three minutes is kept even when a 40 minute old window is open',
      () async {
        usage.events.add(
          ScreenEvent(
            type: ScreenEventType.screenNonInteractive,
            timestamp: DateTime(2026, 11, 19, 22, 20),
          ),
        );
        final now = DateTime(2026, 11, 19, 23);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(
          'reminder_schedule_time_${ReminderPlanner.eveningNotificationId}',
          now.add(const Duration(minutes: 3)).millisecondsSinceEpoch,
        );
        final planner = await makePlanner(
          InMemoryNightRepository(),
          now: now,
          usageSource: usage,
        );
        await planner.scheduleEvening();
        expect(
          notifications.where(
            (call) =>
                call.method == 'cancel' &&
                call.arguments['id'] == ReminderPlanner.eveningNotificationId,
          ),
          isEmpty,
        );
        expect(
          ErrorLog.instance.lines,
          anyElement(
            allOf(
              contains('reminder.evening_kept'),
              contains('reason=reminder_imminent'),
            ),
          ),
        );
      },
    );

    test('missing night posts with the status-bar icon when the date has no row', () async {
      final at = DateTime(2026, 11, 19, 11);
      final planner = await makePlanner(InMemoryNightRepository(), now: at, usageSource: usage);
      const id = ReminderPlanner.missingNightNotificationId;
      await planner.deliverAlarm(id, at);
      final posted = notifications.singleWhere((call) => call.method == 'show');
      expect(posted.arguments['id'], id);
      expect(posted.arguments['platformSpecifics']['icon'], 'ic_notification');
    });

    test(
      'a night row suppresses the missing-night schedule and delivery',
      () async {
        final today = DateTime.now();
        final bedtime = DateTime(today.year, today.month, today.day, 23);
        final morning = DateTime(today.year, today.month, today.day + 1);
        final repository = await _repositoryWithNights([bedtime]);
        final planner = await makePlanner(
          repository,
          now: morning.add(const Duration(hours: 8)),
          usageSource: usage,
        );
        await planner.planMissingNight();
        const id = ReminderPlanner.missingNightNotificationId;
        expect(alarms, isNot(contains(id)));
        expect(
          (await planner.status(kind: ReminderKind.missingNight)).state,
          ReminderState.nightExists,
        );
        final at = morning.add(const Duration(hours: 11));
        final delivery = await makePlanner(
          repository,
          now: at,
          usageSource: usage,
        );
        await delivery.deliverAlarm(id, at);
        expect(
          notifications.where((call) => call.method == 'show' && call.arguments['id'] == id),
          isEmpty,
        );
      },
    );
  });

  group('handleScreenEvents', () {
    test('an unlock ending a detected night schedules the summary morningDelay later', () async {
      final calls = _mockNotificationChannel();
      final repository = InMemoryNightRepository();
      // Anchored to tomorrow rather than today: the gap between the two
      // events must stay within the night-window start hour (20:00-04:00)
      // and under the 12-hour "uncertain reboot gap" threshold, and the
      // resulting notification (unlock + morningDelay) must still be in the
      // future relative to the real clock, which a fixed past date can't
      // guarantee and a same-day gap derived from the current time can't
      // guarantee either.
      final today = DateTime.now();
      final bedtime = DateTime(today.year, today.month, today.day + 1, 23, 0);
      final unlock = bedtime.add(const Duration(hours: 7));
      await repository.upsertNight(start: bedtime, end: unlock, awakenings: 0);
      final planner = await makePlanner(repository);

      await planner.handleScreenEvents([
        ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: bedtime),
        ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: unlock),
      ]);

      final scheduleCall = calls.singleWhere((c) => c.method == 'zonedSchedule');
      final scheduledLocal = DateTime.parse(
        (scheduleCall.arguments as Map)['scheduledDateTimeISO8601'] as String,
      ).toLocal();
      expect(scheduledLocal.difference(unlock), ReminderPlanner.morningDelay);
    });

    test('schedules nothing when the events contain no detected night', () async {
      final calls = _mockNotificationChannel();
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.handleScreenEvents(const []);

      expect(calls.where((c) => c.method == 'zonedSchedule'), isEmpty);
    });
  });

  group('requestPermissions', () {
    test('requests notification and exact alarm permissions', () async {
      final calls = _mockNotificationChannel();
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.requestPermissions();

      expect(calls.any((c) => c.method == 'requestNotificationsPermission'), isTrue);
      expect(calls.any((c) => c.method == 'requestExactAlarmsPermission'), isTrue);
    });
  });

  group('restoreEvening', () {
    test('schedules without prompting when both permissions are already granted', () async {
      final calls = _mockNotificationChannel();
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.restoreEvening();

      expect(calls.any((c) => c.method == 'zonedSchedule'), isTrue);
      expect(planner.eveningEnabled, isTrue);
      expect(calls.any((c) => c.method == 'requestNotificationsPermission'), isFalse);
      expect(calls.any((c) => c.method == 'requestExactAlarmsPermission'), isFalse);
    });

    test('preserves stored true and exposes the blocked reason without prompting', () async {
      SharedPreferences.setMockInitialValues({'reminder_evening_enabled': true});
      final calls = _mockNotificationChannel(exactAlarmsEnabled: false);
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.restoreEvening();

      expect(planner.eveningEnabled, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('reminder_evening_enabled'), isTrue);
      expect((await planner.status(morning: false)).state, ReminderState.exactAlarmDenied);
      expect(calls.any((c) => c.method == 'zonedSchedule'), isFalse);
      expect(calls.any((c) => c.method == 'requestNotificationsPermission'), isFalse);
      expect(calls.any((c) => c.method == 'requestExactAlarmsPermission'), isFalse);
    });
  });

  group('reminder decisions', () {
    test('a scheduled evening reminder records its next scheduled time', () async {
      _mockNotificationChannel();
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      final now = DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 11, 35);
      final planner = await makePlanner(InMemoryNightRepository(), now: now);

      await planner.scheduleEvening();

      final prefs = await SharedPreferences.getInstance();
      final decision = ReminderPlanner.readDecision(prefs, ReminderPlanner.eveningNotificationId);
      expect(decision, isNotNull);
      expect(decision!.reason, 'scheduled');
      expect(decision.next, isNotNull);
      expect(decision.next!.hour, 22);
      expect(decision.next!.minute, 15);
    });

    test('disabling the evening reminder records its reason', () async {
      _mockNotificationChannel();
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.setEveningEnabled(false);

      final prefs = await SharedPreferences.getInstance();
      final decision = ReminderPlanner.readDecision(prefs, ReminderPlanner.eveningNotificationId);
      expect(decision, isNotNull);
      expect(decision!.reason, 'disabled');
      expect(decision.next, isNull);
    });

    test('an unrecognized reason is still recorded verbatim', () async {
      _mockNotificationChannel(exactAlarmsEnabled: false);
      final planner = await makePlanner(InMemoryNightRepository());

      await planner.scheduleEvening();

      final prefs = await SharedPreferences.getInstance();
      final decision = ReminderPlanner.readDecision(prefs, ReminderPlanner.eveningNotificationId);
      expect(decision, isNotNull);
      expect(decision!.reason, 'exactAlarmDenied');
    });

    test('readDecision returns null when nothing was ever recorded', () async {
      _mockNotificationChannel();
      final prefs = await SharedPreferences.getInstance();
      expect(ReminderPlanner.readDecision(prefs, ReminderPlanner.morningNotificationId), isNull);
    });
  });
}
