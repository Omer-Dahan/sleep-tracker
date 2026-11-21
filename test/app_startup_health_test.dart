import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/app.dart';
import 'package:sheket/core/models.dart';
import 'package:sheket/core/reminder_planner.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/nap_screen.dart';

class _EmptyUsageSource extends FakeUsageSource {
  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => call.method == 'initialize' ? true : null,
    );
  });

  testWidgets('startup never calls the Health Connect channel, opted in or not', (tester) async {
    for (final healthWriteEnabled in [false, true]) {
      final healthCalls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('sheket/health'),
        (call) async {
          healthCalls.add(call);
          return null;
        },
      );
      SharedPreferences.setMockInitialValues({'health_write_enabled': healthWriteEnabled});

      final repository = InMemoryNightRepository();
      await repository.upsertNight(
        start: DateTime.now().subtract(const Duration(hours: 8)),
        end: DateTime.now(),
        awakenings: 0,
      );

      await tester.pumpWidget(SheketApp(
        usageSource: FakeUsageSource(),
        nightRepository: repository,
        napRepository: InMemoryNapRepository(),
      ));
      await tester.pumpAndSettle();

      expect(
        healthCalls,
        isEmpty,
        reason: 'the startup path must never touch Health Connect (enabled=$healthWriteEnabled)',
      );
    }
  });

  for (final allowedAtStart in [true, false]) {
    testWidgets(
      allowedAtStart
          ? 'startup schedules evening and morning paths before opening Settings'
          : 'blocked startup preserves the preference and retries on resume',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          ReminderPlanner.permissionAskedKey: true,
          'reminder_evening_enabled': true,
        });
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          const MethodChannel('flutter_timezone'),
          (_) async => 'Asia/Jerusalem',
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('com.omer.sheket/alarm'),
          (_) async => null,
        );
        final scheduled = <int>[];
        var exactAlarmsAllowed = allowedAtStart;
        final notifications = FlutterLocalNotificationsPlugin();
        messenger.setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async {
            switch (call.method) {
              case 'initialize':
              case 'areNotificationsEnabled':
                return true;
              case 'canScheduleExactNotifications':
                return exactAlarmsAllowed;
              case 'pendingNotificationRequests':
                return <Object>[];
              case 'zonedSchedule':
                scheduled.add(call.arguments['id'] as int);
            }
            return null;
          },
        );
        final alarms = <int, int>{};
        messenger.setMockMethodCallHandler(
          const MethodChannel('sheket/reminder_alarms'),
          (call) async {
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
                return null;
            }
          },
        );
        final repository = InMemoryNightRepository();
        await tester.pumpWidget(SheketApp(
          usageSource: _EmptyUsageSource(),
          nightRepository: repository,
          napRepository: InMemoryNapRepository(),
        ));
        await tester.pumpAndSettle();

        if (!allowedAtStart) {
          final prefs = await SharedPreferences.getInstance();
          final planner = ReminderPlanner(
            nightRepository: repository,
            notifications: notifications,
            prefs: prefs,
          );
          expect(scheduled, isEmpty);
          expect(prefs.getBool('reminder_evening_enabled'), isTrue);
          expect((await planner.status()).state, ReminderState.exactAlarmDenied);
          exactAlarmsAllowed = true;
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
        }
        expect(scheduled, [ReminderPlanner.eveningNotificationId]);
        expect(alarms, contains(ReminderPlanner.missingNightNotificationId));
      },
    );
  }

}
