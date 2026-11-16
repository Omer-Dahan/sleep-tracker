import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/health_writer.dart';
import 'package:sheket/data/night_repository.dart';

const _channel = MethodChannel('sheket/health');

void _mockHealthChannel(Future<Object?> Function(MethodCall) handler) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, handler);
}

List<Night> _oneNight() => [
      Night(
        startUtc: DateTime.utc(2026, 1, 1, 22),
        endUtc: DateTime.utc(2026, 1, 2, 6),
        awakenings: 0,
        createdAt: DateTime.utc(2026, 1, 2, 6),
      ),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('a successful write reports success', () async {
    _mockHealthChannel((call) async => 1);
    final outcome = await HealthWriter().writeNights(_oneNight());
    expect(outcome, HealthWriteOutcome.success);
  });

  test('permission_denied maps to HealthWriteOutcome.permissionDenied', () async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'permission_denied'));
    final outcome = await HealthWriter().writeNights(_oneNight());
    expect(outcome, HealthWriteOutcome.permissionDenied);
    expect(await HealthWriter.isWriteDenied(), isTrue);
  });

  test('cancelled maps to HealthWriteOutcome.cancelled', () async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'cancelled'));
    final outcome = await HealthWriter().writeNights(_oneNight());
    expect(outcome, HealthWriteOutcome.cancelled);
  });

  test('unavailable maps to HealthWriteOutcome.unavailable', () async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'unavailable'));
    final outcome = await HealthWriter().writeNights(_oneNight());
    expect(outcome, HealthWriteOutcome.unavailable);
  });

  test('hc_missing maps to HealthWriteOutcome.missingOrOutdated', () async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'hc_missing'));
    final outcome = await HealthWriter().writeNights(_oneNight());
    expect(outcome, HealthWriteOutcome.missingOrOutdated);
  });

  test('hc_update_required maps to HealthWriteOutcome.missingOrOutdated', () async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'hc_update_required'));
    final outcome = await HealthWriter().writeNights(_oneNight());
    expect(outcome, HealthWriteOutcome.missingOrOutdated);
  });

  test('hc_no_permission_screen maps to HealthWriteOutcome.noPermissionScreen', () async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'hc_no_permission_screen'));
    final outcome = await HealthWriter().writeNights(_oneNight());
    expect(outcome, HealthWriteOutcome.noPermissionScreen);
  });

  test('write_failed maps to HealthWriteOutcome.writeFailed', () async {
    _mockHealthChannel((call) async => throw PlatformException(code: 'write_failed'));
    final outcome = await HealthWriter().writeNights(_oneNight());
    expect(outcome, HealthWriteOutcome.writeFailed);
  });

  test('requestPermission calls the channel with no nights', () async {
    final calls = <MethodCall>[];
    _mockHealthChannel((call) async {
      calls.add(call);
      return null;
    });
    final outcome = await HealthWriter().requestPermission();
    expect(outcome, HealthWriteOutcome.success);
    expect(calls, hasLength(1));
    expect((calls.single.arguments as Map)['nights'], isEmpty);
  });

  test('writeNights never touches the channel for an empty list', () async {
    final calls = <MethodCall>[];
    _mockHealthChannel((call) async {
      calls.add(call);
      return null;
    });
    final outcome = await HealthWriter().writeNights(const []);
    expect(outcome, HealthWriteOutcome.success);
    expect(calls, isEmpty);
  });
}
