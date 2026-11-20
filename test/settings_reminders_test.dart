import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/core/sleep_window_preference.dart';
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
  const alarms = MethodChannel('sheket/reminder_alarms');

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
    messenger.setMockMethodCallHandler(alarms, (_) async => null);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('he'),
        supportedLocales: const [Locale('he')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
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
    final reason = find.text(
      notificationsEnabled
          ? 'חסומה: אין הרשאה לתזמון מדויק'
          : 'חסומה: ההתראות כבויות במכשיר',
    );
    for (var i = 0; i < 20 && reason.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    return calls;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('saves the selected sleep window and refuses an inverted edit', (
    tester,
  ) async {
    await pumpSettings(tester);
    expect(find.text('הטווח נלמד אוטומטית מהלילות שלך'), findsOneWidget);

    await tap(tester, find.widgetWithText(TextButton, 'בחר שעה').first);
    await tap(tester, find.widgetWithText(TextButton, 'אישור'));
    final prefs = await SharedPreferences.getInstance();
    expect(SleepWindowPreference.read(prefs), isNull);

    await tap(tester, find.widgetWithText(TextButton, 'בחר שעה'));
    await tap(tester, find.widgetWithText(TextButton, 'אישור'));
    expect(find.text('הלילה יוזהה בין 23:00 ל-07:00'), findsOneWidget);
    expect(prefs.getStringList(SleepWindowPreference.key), ['1380', '420']);

    await tap(tester, find.widgetWithText(TextButton, '07:00'));
    final hours = find.byType(ListWheelScrollView).first;
    (tester.widget<ListWheelScrollView>(hours).controller!
            as FixedExtentScrollController)
        .jumpToItem(22);
    await tester.pumpAndSettle();
    await tap(tester, find.widgetWithText(TextButton, 'אישור'));

    expect(
      find.text('בחר שעת סיום אחרי שעת ההתחלה באותו לילה.'),
      findsOneWidget,
    );
    expect(prefs.getStringList(SleepWindowPreference.key), ['1380', '420']);
    expect(find.text('הלילה יוזהה בין 23:00 ל-07:00'), findsOneWidget);

    await tap(tester, find.widgetWithText(TextButton, 'חזור לטווח האוטומטי'));
    expect(SleepWindowPreference.read(prefs), isNull);
    tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('הטווח נלמד אוטומטית מהלילות שלך'), findsOneWidget);
  });

  testWidgets('editing the sleep start saves only on confirmation', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      SleepWindowPreference.key: ['1380', '420'],
    });
    await pumpSettings(tester);
    final prefs = await SharedPreferences.getInstance();
    final start = find.widgetWithText(TextButton, '23:00');

    await tap(tester, start);
    await tap(tester, find.text('22'));
    await tap(tester, find.text('ביטול'));
    expect(prefs.getStringList(SleepWindowPreference.key), ['1380', '420']);

    await tap(tester, start);
    await tap(tester, find.text('22'));
    await tap(tester, find.text('05'));
    await tap(tester, find.text('אישור'));
    expect(prefs.getStringList(SleepWindowPreference.key), ['1325', '420']);
  });

  testWidgets('moving the start hour wheel forward past midnight wraps', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      SleepWindowPreference.key: ['1380', '420'],
    });
    await pumpSettings(tester);
    final prefs = await SharedPreferences.getInstance();
    final start = find.widgetWithText(TextButton, '23:00');

    await tap(tester, start);
    final hours = find.byType(ListWheelScrollView).first;
    final controller =
        tester.widget<ListWheelScrollView>(hours).controller!
            as FixedExtentScrollController;
    controller.jumpToItem(controller.selectedItem + 2);
    await tester.pumpAndSettle();
    await tap(tester, find.widgetWithText(TextButton, 'אישור'));

    expect(prefs.getStringList(SleepWindowPreference.key), ['60', '420']);
    expect(find.text('הלילה יוזהה בין 01:00 ל-07:00'), findsOneWidget);
  });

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
            findsNWidgets(4),
          );
          final action = find.widgetWithText(
            TextButton,
            notificationBlocked
                ? 'פתיחת הגדרות ההתראות'
                : 'פתיחת הגדרות תזמון מדויק',
          );
          expect(action, findsNWidgets(4));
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
