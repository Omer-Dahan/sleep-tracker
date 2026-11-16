import 'dart:async';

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

const _notificationsChannel = MethodChannel('dexterous.com/flutter/local_notifications');

Widget _wrap(Widget child) => MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('he'),
      home: Directionality(textDirection: TextDirection.rtl, child: child),
    );

/// Throws once [gate] completes, instead of returning normally, so a test
/// can both observe the busy state and exercise the unexpected-exception
/// path in `_setSensorCorroborationEnabled`.
class _GatedThrowingSensorSource extends FakeSensorSource {
  _GatedThrowingSensorSource(this.gate);

  final Completer<void> gate;

  @override
  Future<SensorRegistrationOutcome> register() async {
    await gate.future;
    throw Exception('boom');
  }
}

/// Simulates a hung native channel: [register] never completes, so only
/// [BoundedSensorSource.registerBounded]'s timeout can resolve it.
class _NeverCompletingSensorSource extends FakeSensorSource {
  @override
  Future<SensorRegistrationOutcome> register() => Completer<SensorRegistrationOutcome>().future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AndroidFlutterLocalNotificationsPlugin.registerWith();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _notificationsChannel,
      (call) async => switch (call.method) {
        'initialize' => true,
        'requestNotificationsPermission' => true,
        'requestExactAlarmsPermission' => true,
        _ => null,
      },
    );
  });

  testWidgets('a successful registration turns the toggle on with no status message', (tester) async {
    final sensorSource = FakeSensorSource();
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
      sensorSource: sensorSource,
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).at(3)) as Switch).value, isTrue);
    expect(find.text(AppStrings.settingsSensorExplanation), findsOneWidget);
  });

  testWidgets('a denied permission keeps the toggle off and shows the Hebrew explanation', (tester) async {
    final sensorSource = FakeSensorSource()..registerOutcome = SensorRegistrationOutcome.permissionDenied;
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
      sensorSource: sensorSource,
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).at(3)) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsSensorDenied), findsOneWidget);
  });

  testWidgets('a cancelled permission request keeps the toggle off and shows the Hebrew explanation',
      (tester) async {
    final sensorSource = FakeSensorSource()..registerOutcome = SensorRegistrationOutcome.cancelled;
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
      sensorSource: sensorSource,
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).at(3)) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsSensorDenied), findsOneWidget);
  });

  testWidgets('missing Play services or Sleep API keeps the toggle off and explains why', (tester) async {
    final sensorSource = FakeSensorSource()..registerOutcome = SensorRegistrationOutcome.unavailable;
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
      sensorSource: sensorSource,
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).at(3)) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsSensorUnavailable), findsOneWidget);
  });

  testWidgets(
      'an unexpected exception shows a busy state, keeps the toggle off and reports it as a failure',
      (tester) async {
    final gate = Completer<void>();
    final sensorSource = _GatedThrowingSensorSource(gate);
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
      sensorSource: sensorSource,
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).at(3)) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsSensorRequestFailed('Exception: boom')), findsOneWidget);
  });

  testWidgets(
      'a native call that never completes lands on unavailable once the bound times out',
      (tester) async {
    final sensorSource = _NeverCompletingSensorSource();
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
      sensorSource: sensorSource,
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(sensorSourceCallTimeout);
    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect((tester.widget(find.byType(Switch).at(3)) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsSensorUnavailable), findsOneWidget);
  });
}
