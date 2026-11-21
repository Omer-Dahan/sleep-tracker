import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/settings_screen.dart';
import 'package:sheket/ui/strings.dart';
import 'package:sheket/ui/theme/app_theme.dart';

const _napTimerChannel = MethodChannel('sheket/nap_timer');

Widget _wrap(Widget child) => MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('he'),
      home: Directionality(textDirection: TextDirection.rtl, child: child),
    );

Future<void> _openSettings(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(430, 3000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(_wrap(SettingsScreen(
    usageSource: FakeUsageSource(),
    nightRepository: InMemoryNightRepository(),
    sensorSource: FakeSensorSource(),
  )));
  await tester.pumpAndSettle();
}

Future<void> _tapTestAlarm(WidgetTester tester) async {
  final button = find.widgetWithText(TextButton, AppStrings.settingsNapTestAction);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AndroidFlutterLocalNotificationsPlugin.registerWith();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_napTimerChannel, null);
  });

  testWidgets('armed reports the Hebrew armed sentence', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_napTimerChannel, (call) async {
      expect(call.method, 'showNapAlarmNow');
      return {'armed': true, 'fullScreenAllowed': true};
    });
    await _openSettings(tester);
    await _tapTestAlarm(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining(AppStrings.settingsNapTestArmed), findsOneWidget);
    expect(
      find.textContaining(AppStrings.settingsNapTestFullScreenAllowed(true)),
      findsOneWidget,
    );
  });

  testWidgets('full_screen_denied reports the Hebrew full-screen sentence', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_napTimerChannel, (call) async {
      return {'armed': false, 'reason': 'full_screen_denied', 'fullScreenAllowed': false};
    });
    await _openSettings(tester);
    await _tapTestAlarm(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining(AppStrings.settingsNapTestFullScreenDenied), findsOneWidget);
  });

  testWidgets('exact_alarm_denied reports the Hebrew exact-alarm sentence', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_napTimerChannel, (call) async {
      return {'armed': false, 'reason': 'exact_alarm_denied', 'fullScreenAllowed': true};
    });
    await _openSettings(tester);
    await _tapTestAlarm(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining(AppStrings.settingsNapTestExactAlarmDenied), findsOneWidget);
  });

  testWidgets('notifications_disabled reports the Hebrew notifications sentence', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_napTimerChannel, (call) async {
      return {'armed': false, 'reason': 'notifications_disabled', 'fullScreenAllowed': true};
    });
    await _openSettings(tester);
    await _tapTestAlarm(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining(AppStrings.settingsNapTestNotificationsDisabled), findsOneWidget);
  });

  testWidgets('an unrecognised failure reason reports the generic failure sentence', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_napTimerChannel, (call) async {
      return {'armed': false, 'reason': 'unconfirmed', 'fullScreenAllowed': true};
    });
    await _openSettings(tester);
    await _tapTestAlarm(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining(AppStrings.settingsNapTestFailure('unconfirmed')), findsOneWidget);
  });

  testWidgets('a missing native plugin reports the generic failure sentence', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_napTimerChannel, null);
    await _openSettings(tester);
    await _tapTestAlarm(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining('ההתראה לא הופעלה:'), findsOneWidget);
  });

  testWidgets('the default duration and escalating sound switch persist', (tester) async {
    await _openSettings(tester);

    final napSwitch = find.descendant(
      of: find.ancestor(
        of: find.text(AppStrings.settingsNapEscalatingSound),
        matching: find.byType(Row),
      ),
      matching: find.byType(Switch),
    );
    await tester.ensureVisible(napSwitch.first);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(napSwitch.first).value, isTrue);
    await tester.tap(napSwitch.first);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(napSwitch.first).value, isFalse);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('nap_escalating_sound'), isFalse);
  });
}
