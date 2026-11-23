import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/core/error_log.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('sheket/diagnostics-test');
  const settingsChannel = MethodChannel('sheket/reminders-test');
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('error_log_test');
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(settingsChannel, null);
    await dir.delete(recursive: true);
  });

  ErrorLog newLog() => ErrorLog(
        directory: () async => dir,
        clock: () => DateTime(2026, 11, 16, 7, 42, 3, 118),
        diagnosticsChannel: channel,
        settingsChannel: settingsChannel,
      );

  test('traces one millisecond-stamped line per step to the log file', () async {
    final log = newLog()
      ..trace('sensor.tap', 'value=true')
      ..trace('sensor.native.reply', 'code=ok');
    await log.flush();

    final lines = await (await log.logFile()).readAsLines();
    expect(lines, [
      '2026-11-16T07:42:03.118 sensor.tap value=true',
      '2026-11-16T07:42:03.118 sensor.native.reply code=ok',
    ]);
  });

  test('keeps lines from a previous run and caps the ring buffer', () async {
    final first = newLog()..trace('old.step');
    await first.flush();

    final second = newLog();
    for (var i = 0; i < errorLogMaxLines; i++) {
      second.trace('step', '$i');
    }
    await second.flush();

    final lines = await (await second.logFile()).readAsLines();
    expect(lines, hasLength(errorLogMaxLines));
    expect(lines.first, endsWith('step 0'));
    expect(lines.last, endsWith('step ${errorLogMaxLines - 1}'));
  });

  test('export returns the trace and the native error file', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'readNativeError' => 'java.lang.IllegalStateException: boom',
        'readErrorLog' => throw PlatformException(code: 'read_failed'),
        _ => null,
      };
    });
    final log = newLog()..trace('sensor.final', 'enabled=false status=requestFailed');

    final files = await log.exportFiles();

    expect(files, hasLength(2));
    final trace = await files[0].readAsString();
    expect(trace, contains('sensor.final enabled=false status=requestFailed'));
    expect(trace, contains('log.export'));
    final native = await files[1].readAsString();
    expect(native, contains('IllegalStateException: boom'));
    expect(native, contains('(unreadable: PlatformException(read_failed'));
  });

  test('export header starts with the app version and carries device and channel info', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'appVersion' => '1.3.8+30',
        _ => null,
      };
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(settingsChannel, (call) async {
      return switch (call.method) {
        'notificationDiagnostics' => {
            'androidRelease': '14',
            'androidSdk': 34,
            'manufacturer': 'Google',
            'model': 'Pixel 7',
            'notificationsEnabled': true,
            'exactAlarmAllowed': true,
            'fullScreenIntentAllowed': true,
            'channels': {
              'evening_reminder': 'high',
              'wake_alarm': 'high',
              'nap_alarm': 'blocked',
            },
          },
        _ => null,
      };
    });
    final log = newLog();

    final header = await log.diagnosticsHeader();
    final files = await log.exportFiles();
    final native = await files[1].readAsString();

    expect(header, startsWith('app 1.3.8+30'));
    expect(header, contains('android 14 (API 34)'));
    expect(header, contains('device Google Pixel 7'));
    expect(header, contains('channel nap_alarm=blocked'));
    expect(native, startsWith(header));
  });

  test('a failing native read yields unknown for every field and does not throw', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'unavailable');
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(settingsChannel, (call) async {
      throw PlatformException(code: 'unavailable');
    });
    final log = newLog();

    final header = await log.diagnosticsHeader();

    expect(header, startsWith('app unknown'));
    expect(header, contains('android unknown (API unknown)'));
    expect(header, contains('device unknown unknown'));
    expect(header, contains('channel evening_reminder=unknown'));
    expect(header, contains('channel wake_alarm=unknown'));
    expect(header, contains('channel nap_alarm=unknown'));
  });
}
