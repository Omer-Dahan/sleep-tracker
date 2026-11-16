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

/// Every [SensorSource] call hangs, like a native channel that never replies.
class _HangingSensorSource extends FakeSensorSource {
  @override
  Future<bool> hasPermission() => Completer<bool>().future;

  @override
  Future<SensorRegistrationOutcome> register() => Completer<SensorRegistrationOutcome>().future;

  @override
  Future<List<SensorEvent>> eventsSince(DateTime since) => Completer<List<SensorEvent>>().future;
}

/// Registration succeeds after [delay], so the repository write starts late
/// enough that only the watchdog can end the attempt in time.
class _SlowSensorSource extends FakeSensorSource {
  _SlowSensorSource(this.delay);

  final Duration delay;

  @override
  Future<SensorRegistrationOutcome> register() async {
    await Future<void>.delayed(delay);
    return SensorRegistrationOutcome.success;
  }
}

/// The sensor corroboration writes (enable with its backfill, and disable)
/// never complete when their flag is set.
class _HangingNightRepository extends InMemoryNightRepository {
  bool hangEnable = true;
  bool hangDisable = true;

  @override
  Future<void> enableSensorCorroboration(SensorSource source, {int days = 7, DateTime? now}) =>
      hangEnable ? Completer<void>().future : super.enableSensorCorroboration(source, days: days, now: now);

  @override
  Future<void> disableSensorCorroboration() =>
      hangDisable ? Completer<void>().future : super.disableSensorCorroboration();
}

bool _switchValue(WidgetTester tester) => (tester.widget(find.byType(Switch).at(3)) as Switch).value;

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

  testWidgets('when every inner call hangs the row still ends in a terminal state within the watchdog',
      (tester) async {
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: _HangingNightRepository(),
      sensorSource: _HangingSensorSource(),
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(sensorWatchdogTimeout);
    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_switchValue(tester), isFalse);
    expect(find.text(AppStrings.settingsSensorExplanation), findsNothing);
  });

  testWidgets('a hanging enable write times out to a failure with the toggle off', (tester) async {
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: _HangingNightRepository(),
      sensorSource: FakeSensorSource(),
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(sensorRepositoryCallTimeout);
    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_switchValue(tester), isFalse);
    expect(find.text(AppStrings.settingsSensorRequestFailed('timed out')), findsOneWidget);
  });

  testWidgets('the watchdog clears the busy row at six seconds even before the inner timeouts fire',
      (tester) async {
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: _HangingNightRepository(),
      sensorSource: _SlowSensorSource(const Duration(seconds: 4)),
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).at(3));
    await tester.pump();
    await tester.pump(sensorWatchdogTimeout - const Duration(milliseconds: 1));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_switchValue(tester), isFalse);
    expect(find.text(AppStrings.settingsSensorRequestFailed('timed out')), findsOneWidget);

    // The repository bound fires later; the stale attempt must not touch the row.
    await tester.pump(sensorRepositoryCallTimeout);
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_switchValue(tester), isFalse);
  });

  testWidgets('a hanging disable write leaves the toggle on with a failure instead of spinning',
      (tester) async {
    final repository = _HangingNightRepository()..hangEnable = false;
    await tester.pumpWidget(_wrap(SettingsScreen(
      usageSource: FakeUsageSource(),
      nightRepository: repository,
      sensorSource: FakeSensorSource(),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).at(3));
    await tester.pumpAndSettle();
    expect(_switchValue(tester), isTrue);

    await tester.tap(find.byType(Switch).at(3));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(sensorWatchdogTimeout);
    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_switchValue(tester), isTrue);
    expect(find.text(AppStrings.settingsSensorRequestFailed('timed out')), findsOneWidget);
  });

  group('SensorCorroborationRow', () {
    Widget row({required SensorCorroborationStatus status, bool busy = false, String? reason}) => _wrap(
          Scaffold(
            body: SensorCorroborationRow(
              enabled: false,
              busy: busy,
              status: status,
              failureReason: reason,
              onChanged: (_) {},
            ),
          ),
        );

    const dbReason = 'DatabaseException(error database_closed)';

    for (final status in SensorCorroborationStatus.values) {
      testWidgets('status ${status.name} shows a visible line and no spinner once idle', (tester) async {
        await tester.pumpWidget(row(status: status, reason: dbReason));

        final line = SensorCorroborationRow.subtitleFor(status, dbReason);
        expect(line.trim(), isNotEmpty);
        expect(find.text(line), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(Switch), findsOneWidget);
      });
    }

    testWidgets('requestFailed shows the reason text in the failure line', (tester) async {
      await tester.pumpWidget(row(status: SensorCorroborationStatus.requestFailed, reason: dbReason));

      expect(find.text(AppStrings.settingsSensorRequestFailed(dbReason)), findsOneWidget);
    });

    testWidgets('requestFailed without a reason still names a failure', (tester) async {
      await tester.pumpWidget(row(status: SensorCorroborationStatus.requestFailed));

      expect(find.text(AppStrings.settingsSensorRequestFailed('unknown error')), findsOneWidget);
    });

    testWidgets('the spinner shows only while busy', (tester) async {
      await tester.pumpWidget(row(status: SensorCorroborationStatus.none, busy: true));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(Switch), findsNothing);

      await tester.pumpWidget(row(status: SensorCorroborationStatus.requestFailed, reason: dbReason));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(AppStrings.settingsSensorRequestFailed(dbReason)), findsOneWidget);
    });
  });
}
