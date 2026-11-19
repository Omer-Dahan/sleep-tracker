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

const _healthChannel = MethodChannel('sheket/health');
const _notificationsChannel = MethodChannel('dexterous.com/flutter/local_notifications');

Widget _wrap(Widget child) => MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('he'),
      home: Directionality(textDirection: TextDirection.rtl, child: child),
    );

void _mockHealthChannel(Future<Object?> Function(MethodCall) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_healthChannel, handler);
}

Future<InMemoryNightRepository> _repositoryWithOneNight() async {
  final repository = InMemoryNightRepository();
  await repository.upsertNight(
    start: DateTime.now().subtract(const Duration(hours: 8)),
    end: DateTime.now(),
    awakenings: 0,
  );
  return repository;
}

bool _isEmptyNights(MethodCall call) => ((call.arguments as Map)['nights'] as List).isEmpty;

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

  testWidgets('turning the toggle on shows a busy state then grants + backfills in the background',
      (tester) async {
    final permissionGate = Completer<void>();
    final backfillGate = Completer<void>();
    final backfillCalls = <MethodCall>[];
    _mockHealthChannel((call) async {
      if (_isEmptyNights(call)) {
        await permissionGate.future;
        return null;
      }
      backfillCalls.add(call);
      await backfillGate.future;
      return 1;
    });

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    permissionGate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(Switch).first, findsOneWidget);
    expect((tester.widget(find.byType(Switch).first) as Switch).value, isTrue);
    expect(find.text(AppStrings.settingsHealthWriteBackfilling), findsOneWidget);
    expect(backfillCalls, hasLength(1));

    backfillGate.complete();
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.settingsHealthWriteBackfilling), findsNothing);
  });

  testWidgets('a denied permission keeps the toggle off and shows the Hebrew explanation', (tester) async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'permission_denied'));

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).first) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsHealthWriteDenied), findsOneWidget);
  });

  testWidgets('Health Connect being unavailable keeps the toggle off and explains why', (tester) async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'unavailable'));

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).first) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsHealthWriteUnavailable), findsOneWidget);
  });

  testWidgets('Health Connect missing keeps the toggle off and offers to open the store', (tester) async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'hc_missing'));

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).first) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsHealthWriteMissing), findsOneWidget);
    expect(find.text(AppStrings.settingsHealthWriteOpenStore), findsOneWidget);
  });

  testWidgets('Health Connect needing an update keeps the toggle off and offers to open the store',
      (tester) async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'hc_update_required'));

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).first) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsHealthWriteMissing), findsOneWidget);
    expect(find.text(AppStrings.settingsHealthWriteOpenStore), findsOneWidget);
  });

  testWidgets('a missing permission screen keeps the toggle off and explains without a store button',
      (tester) async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'hc_no_permission_screen'));

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).first) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsHealthWriteNoPermissionScreen), findsOneWidget);
    expect(find.text(AppStrings.settingsHealthWriteOpenStore), findsNothing);
  });

  testWidgets('a generic write failure keeps the toggle off and reports the failure', (tester) async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'write_failed'));

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).first) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsHealthWriteFailed), findsOneWidget);
  });

  testWidgets('an unexpected exception keeps the toggle off and shows a generic Hebrew explanation',
      (tester) async {
    // A raw (non-MethodCall) reply the codec can't parse, so invokeMethod
    // throws a FormatException instead of the PlatformException HealthWriter
    // already knows how to map.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      _healthChannel.name,
      (ByteData? message) async => ByteData(0),
    );

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect((tester.widget(find.byType(Switch).first) as Switch).value, isFalse);
    expect(find.text(AppStrings.settingsHealthWriteUnexpectedError), findsOneWidget);
  });

  testWidgets('tapping the toggle a second time while busy is ignored', (tester) async {
    final gate = Completer<void>();
    final calls = <MethodCall>[];
    _mockHealthChannel((call) async {
      calls.add(call);
      await gate.future;
      return null;
    });

    final repository = await _repositoryWithOneNight();
    await tester.pumpWidget(_wrap(SettingsScreen(usageSource: FakeUsageSource(), nightRepository: repository, sensorSource: FakeSensorSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final healthRow = find.ancestor(
      of: find.text(AppStrings.settingsHealthWriteToggle),
      matching: find.byType(InkWell),
    ).first;
    expect(find.descendant(of: healthRow, matching: find.byType(Switch)), findsNothing);

    // No switch is rendered while busy, so there is nothing to tap again.
    expect(calls, hasLength(1));
    gate.complete();
    await tester.pumpAndSettle();
  });
}
