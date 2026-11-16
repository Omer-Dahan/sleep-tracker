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
  })  : _directory = directory ?? getApplicationSupportDirectory,
        _clock = clock ?? DateTime.now,
        _channel = diagnosticsChannel;

  /// The app-wide log the sensor flow and the export action share.
  static ErrorLog instance = ErrorLog();

  static const traceFileName = 'sheket_trace.log';
  static const nativeFileName = 'sheket_native_errors.txt';

  final Future<Directory> Function() _directory;
  final DateTime Function() _clock;
  final MethodChannel _channel;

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
    final crash = await _readNative('readNativeError');
    final caught = await _readNative('readErrorLog');
    return '# Exported ${_stamp(_clock())}\n\n'
        '## Last uncaught native crash\n${crash ?? '(none)'}\n\n'
        '## Caught native errors\n${caught ?? '(none)'}\n';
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
