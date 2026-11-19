import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sheket/core/clock_alarm.dart';
import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/core/sleep_window_preference.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AndroidFlutterLocalNotificationsPlugin.registerWith();
  testWidgets(
    'alarm settings persist, update the wake time and cancel on disable',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        SleepWindowPreference.key: ['1395', '420'],
      });
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const channel = MethodChannel('com.omer.sheket/alarm');
      final messenger = tester.binding.defaultBinaryMessenger;
      final cancellations = <Map<Object?, Object?>>[];
      int? pending;
      String? blocked;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'armClockAlarm':
            if (blocked != null) return {'reason': blocked};
            pending = call.arguments['time'] as int;
          case 'cancelClockAlarm':
            cancellations.add(call.arguments as Map<Object?, Object?>);
            pending = null;
        }
        return {if (pending != null) 'mechanism': 'system', 'time': pending};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final repository = InMemoryNightRepository();
      final usage = FakeUsageSource();
      Future<ClockAlarm> openSettings() async {
        final alarm = ClockAlarm(
          repository,
          usage,
          () => DateTime(2026, 11, 19, 22),
        );
        addTearDown(alarm.dispose);
        alarm.foreground(true);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('he'),
            supportedLocales: const [Locale('he')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: SettingsScreen(
              clockAlarm: alarm,
              usageSource: usage,
              nightRepository: repository,
              sensorSource: FakeSensorSource(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        return alarm;
      }

      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      final alarm = await openSettings();
      final duration = find.byType(DropdownButton<int>);
      final alarmSwitch = find.descendant(
        of: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'הפעל שעון מעורר',
        ),
        matching: find.byType(Switch),
      );
      expect(tester.widget<DropdownButton<int>>(duration).value, 480);
      expect(find.widgetWithText(TextButton, '09:00'), findsOneWidget);
      expect(
        find.text('השעון יכוון ל-07:15, שמונה שעות אחרי תחילת השינה.'),
        findsOneWidget,
      );

      await tap(duration);
      await tap(find.text('9.5 שעות').last);
      expect(alarm.time, DateTime(2026, 11, 20, 8, 45));

      await tap(find.widgetWithText(TextButton, '09:00'));
      await tap(find.text('08'));
      final minutes = find.byType(ListWheelScrollView).last;
      (tester.widget<ListWheelScrollView>(minutes).controller!
              as FixedExtentScrollController)
          .jumpToItem(6);
      await tester.pumpAndSettle();
      await tap(find.widgetWithText(TextButton, 'אישור'));
      expect(
        find.text('השעון יכוון ל-08:30, לפי השעה שקבעת ב״לא אחרי״.'),
        findsOneWidget,
      );

      cancellations.clear();
      await tap(alarmSwitch);
      expect(cancellations, [
        {'hour': 8, 'minute': 30},
      ]);
      expect(pending, isNull);
      expect(find.text('השעון המעורר כבוי בהגדרות.'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      SharedPreferences.resetStatic();
      await openSettings();
      expect(tester.widget<DropdownButton<int>>(duration).value, 570);
      expect(find.widgetWithText(TextButton, '08:30'), findsOneWidget);
      expect(tester.widget<Switch>(alarmSwitch).value, isFalse);
      expect(pending, isNull);

      blocked = 'exact_alarm_denied';
      await tap(alarmSwitch);
      expect(
        find.text('השעון לא כוון כי אין הרשאה לתזמון מדויק.'),
        findsOneWidget,
      );
    },
  );
}
