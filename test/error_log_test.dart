import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/core/error_log.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('sheket/diagnostics-test');
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('error_log_test');
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await dir.delete(recursive: true);
  });

  ErrorLog newLog() => ErrorLog(
        directory: () async => dir,
        clock: () => DateTime(2026, 11, 16, 7, 42, 3, 118),
        diagnosticsChannel: channel,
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
}
