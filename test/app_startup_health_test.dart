import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/app.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';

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
      ));
      await tester.pumpAndSettle();

      expect(
        healthCalls,
        isEmpty,
        reason: 'the startup path must never touch Health Connect (enabled=$healthWriteEnabled)',
      );
    }
  });
}
