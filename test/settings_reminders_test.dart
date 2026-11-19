import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AndroidFlutterLocalNotificationsPlugin.registerWith();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const notifications = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );
  const settings = MethodChannel('sheket/reminders');

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<List<String>> pumpSettings(
    WidgetTester tester, {
    bool notificationsEnabled = true,
    bool failShow = false,
  }) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add(call.method);
      if (call.method == 'show' && failShow) {
        throw PlatformException(code: 'test_notification_failure');
      }
      return switch (call.method) {
        'initialize' => true,
        'areNotificationsEnabled' => notificationsEnabled,
        'canScheduleExactNotifications' => false,
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(settings, (call) async {
      calls.add(call.method);
      return null;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: SettingsScreen(
            usageSource: FakeUsageSource(),
            nightRepository: InMemoryNightRepository(),
            sensorSource: FakeSensorSource(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return calls;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  group('blocked reminder status', () {
    for (final notificationBlocked in [true, false]) {
      testWidgets(
        'renders Hebrew reason and opens matching settings (notifications blocked: $notificationBlocked)',
        (tester) async {
          final calls = await pumpSettings(
            tester,
            notificationsEnabled: !notificationBlocked,
          );
          expect(calls, contains('areNotificationsEnabled'));
          expect(
            find.text(
              notificationBlocked
                  ? 'חסומה: ההתראות כבויות במכשיר'
                  : 'חסומה: אין הרשאה לתזמון מדויק',
            ),
            findsNWidgets(2),
          );
          final action = find.widgetWithText(
            TextButton,
            notificationBlocked
                ? 'פתיחת הגדרות ההתראות'
                : 'פתיחת הגדרות תזמון מדויק',
          );
          expect(action, findsNWidgets(2));
          await tap(tester, action.first);
          expect(
            calls,
            contains(
              notificationBlocked
                  ? 'openNotificationSettings'
                  : 'openExactAlarmSettings',
            ),
          );
        },
      );
    }
  });

  group('test notification result', () {
    for (final failShow in [false, true]) {
      testWidgets(
        'renders Hebrew result after immediate show (failure: $failShow)',
        (tester) async {
          final calls = await pumpSettings(tester, failShow: failShow);
          await tap(
            tester,
            find.widgetWithText(TextButton, 'שלח התראת בדיקה עכשיו'),
          );
          expect(calls.where((method) => method == 'show'), hasLength(1));
          expect(calls, isNot(contains('zonedSchedule')));
          expect(
            find.text(
              failShow ? 'שליחת התראת הבדיקה נכשלה.' : 'התראת הבדיקה נשלחה.',
            ),
            findsOneWidget,
          );
        },
      );
    }
  });
}
