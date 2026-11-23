import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Lines kept in the trace file; older lines fall off the front.
const errorLogMaxLines = 500;

/// Max time to wait on the native side while collecting the export.
const errorLogNativeReadTimeout = Duration(seconds: 4);

/// A local, append-only ring buffer of diagnostic lines, one per step of a
/// flow, each stamped to the millisecond. It lives in the app support
/// directory and never leaves the device unless the owner exports it.
///
/// [trace] is synchronous and never throws, so call sites can sprinkle it
/// through a flow without changing its control path. Writes are serialized
/// in the background; [flush] waits for them.
class ErrorLog {
  ErrorLog({
    Future<Directory> Function()? directory,
    DateTime Function()? clock,
    MethodChannel diagnosticsChannel = const MethodChannel('sheket/diagnostics'),
    MethodChannel settingsChannel = const MethodChannel('sheket/reminders'),
  })  : _directory = directory ?? getApplicationSupportDirectory,
        _clock = clock ?? DateTime.now,
        _channel = diagnosticsChannel,
        _remindersChannel = settingsChannel;

  /// The app-wide log the sensor flow and the export action share.
  static ErrorLog instance = ErrorLog();

  static const traceFileName = 'sheket_trace.log';
  static const nativeFileName = 'sheket_native_errors.txt';

  static const _notificationChannelIds = ['evening_reminder', 'wake_alarm', 'nap_alarm'];

  final Future<Directory> Function() _directory;
  final DateTime Function() _clock;
  final MethodChannel _channel;
  final MethodChannel _remindersChannel;

  final List<String> _lines = [];
  bool _loaded = false;
  Future<void> _pending = Future.value();

  /// The lines traced so far (including ones loaded from a previous run once
  /// the first write has happened), oldest first.
  List<String> get lines => List.unmodifiable(_lines);

  /// Records one step, e.g. `trace('sensor.tap', 'value=true')`.
  void trace(String step, [String? detail]) {
    final line = detail == null || detail.isEmpty ? '${_stamp(_clock())} $step' : '${_stamp(_clock())} $step $detail';
    _lines.add(line);
    _trim();
    _pending = _pending.then((_) => _persist()).catchError((Object _) {
      // The trace must never break the flow it is tracing.
    });
  }

  /// Completes once every line traced so far has been written.
  Future<void> flush() => _pending;

  Future<File> logFile() async => File('${(await _directory()).path}/$traceFileName');

  /// Writes the trace and the native error reports to files and returns
  /// them, ready to hand to the share sheet.
  Future<List<File>> exportFiles() async {
    trace('log.export');
    await flush();
    final log = await logFile();
    if (!await log.exists()) {
      await log.writeAsString('${_lines.join('\n')}\n', flush: true);
    }
    final native = File('${(await _directory()).path}/$nativeFileName');
    await native.writeAsString(await _nativeReport(), flush: true);
    return [log, native];
  }

  Future<void> _persist() async {
    final file = await logFile();
    if (!_loaded) {
      _loaded = true;
      if (await file.exists()) {
        final previous = (await file.readAsLines()).where((line) => line.isNotEmpty);
        _lines.insertAll(0, previous);
        _trim();
      }
    }
    await file.writeAsString('${_lines.join('\n')}\n', flush: true);
  }

  void _trim() {
    if (_lines.length > errorLogMaxLines) {
      _lines.removeRange(0, _lines.length - errorLogMaxLines);
    }
  }

  Future<String> _nativeReport() async {
    final header = await diagnosticsHeader();
    final crash = await _readNative('readNativeError');
    final caught = await _readNative('readErrorLog');
    return '$header\n\n'
        '# Exported ${_stamp(_clock())}\n\n'
        '## Last uncaught native crash\n${crash ?? '(none)'}\n\n'
        '## Caught native errors\n${caught ?? '(none)'}\n';
  }

  /// `app <version>`, `android <release> (API <sdk>)`, `device <make> <model>`,
  /// the notification/alarm permission flags and one line per notification
  /// channel's importance. A value that could not be read prints `unknown`
  /// rather than a guess.
  Future<String> diagnosticsHeader() async {
    final version = await _readVersion();
    final diagnostics = await _readNotificationDiagnostics();
    String field(String key) {
      final value = diagnostics?[key];
      return value == null ? 'unknown' : value.toString();
    }

    final channels = diagnostics?['channels'];
    String channelLine(String id) {
      final importance = channels is Map ? channels[id] : null;
      return 'channel $id=${importance == null ? 'unknown' : importance.toString()}';
    }

    return [
      'app $version',
      'android ${field('androidRelease')} (API ${field('androidSdk')})',
      'device ${field('manufacturer')} ${field('model')}',
      'notificationsEnabled=${field('notificationsEnabled')}',
      'exactAlarmAllowed=${field('exactAlarmAllowed')}',
      'fullScreenIntentAllowed=${field('fullScreenIntentAllowed')}',
      for (final id in _notificationChannelIds) channelLine(id),
    ].join('\n');
  }

  Future<String> _readVersion() async {
    try {
      final version = await _channel.invokeMethod<String>('appVersion');
      return version == null || version.isEmpty ? 'unknown' : version;
    } catch (_) {
      return 'unknown';
    }
  }

  Future<Map<Object?, Object?>?> _readNotificationDiagnostics() async {
    try {
      return await _remindersChannel.invokeMapMethod<Object?, Object?>('notificationDiagnostics');
    } catch (_) {
      return null;
    }
  }

  Future<String?> _readNative(String method) async {
    try {
      final text = await _channel.invokeMethod<String>(method).timeout(errorLogNativeReadTimeout);
      return text == null || text.trim().isEmpty ? null : text.trim();
    } catch (e) {
      return '(unreadable: $e)';
    }
  }

  /// Local time to the millisecond, e.g. `2026-11-16T07:42:03.118`.
  static String _stamp(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    final local = time.toLocal();
    return '${local.year}-${two(local.month)}-${two(local.day)}T'
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}.'
        '${local.millisecond.toString().padLeft(3, '0')}';
  }
}
