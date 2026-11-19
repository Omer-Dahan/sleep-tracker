import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'core/reminder_planner.dart';

void main() {
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();

    FlutterError.onError = (FlutterErrorDetails details) {
      FlutterError.presentError(details);
      debugPrint('Unhandled Flutter error: ${details.exceptionAsString()}');
    };
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      debugPrint('Unhandled platform error: $error\n$stack');
      return true;
    };

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    runApp(SheketApp());
  }, (Object error, StackTrace stack) {
    debugPrint('Unhandled zone error: $error\n$stack');
  });
}

@pragma('vm:entry-point')
Future<void> runReminderAlarm() async {
  WidgetsFlutterBinding.ensureInitialized();
  await runBackgroundReminder();
}
