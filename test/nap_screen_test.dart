import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/ui/screens/nap_screen.dart';
import 'package:sheket/ui/strings.dart';
import 'package:sheket/ui/theme/app_theme.dart';

const _channel = MethodChannel('sheket/nap_timer');

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('he'),
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  testWidgets('idle view shows the default duration, wake time and presets', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    // "20" appears twice: the big number and its own selected preset chip.
    expect(find.text('20'), findsNWidgets(2));
    expect(find.text(AppStrings.napWakeUntil('13:20')), findsOneWidget);
    expect(find.text(AppStrings.napStartButton), findsOneWidget);
    expect(find.text(AppStrings.napEditRemindersButton), findsOneWidget);
    expect(find.text('30'), findsOneWidget);
    expect(find.text('45'), findsOneWidget);
    expect(find.text('90'), findsOneWidget);
  });

  testWidgets('starting a nap arms the native timer and shows the countdown', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => call.method == 'armNapTimer' ? {'armed': true} : {},
    );
    final repository = InMemoryNapRepository();
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napStartButton));
    await tester.pumpAndSettle();

    expect(find.text('20:00'), findsOneWidget);
    expect(find.text(AppStrings.napRunningSummary('13:20', 20)), findsOneWidget);
    expect(find.text(AppStrings.napAddFiveMinutes), findsOneWidget);
    expect(find.text(AppStrings.napCancelButton), findsOneWidget);
    expect(await repository.runningNap(), isNotNull);
  });

  testWidgets('a denied full-screen-intent permission shows one Hebrew line', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => {'armed': false, 'reason': 'full_screen_denied'},
    );
    final repository = InMemoryNapRepository();
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napStartButton));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napArmFullScreenDenied), findsOneWidget);
    expect(find.text(AppStrings.napStartButton), findsOneWidget);
    expect(await repository.runningNap(), isNull);
  });

  testWidgets('an exact-alarm denial also shows one terminal Hebrew line', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => {'armed': false, 'reason': 'exact_alarm_denied'},
    );
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napStartButton));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napArmExactAlarmDenied), findsOneWidget);
  });

  testWidgets('cancelling a running nap asks for confirmation before ending it', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => call.method == 'armNapTimer' ? {'armed': true} : {},
    );
    final repository = InMemoryNapRepository();
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napStartButton));
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napCancelButton));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napCancelConfirmTitle), findsOneWidget);
    expect(await repository.runningNap(), isNotNull);

    await tester.tap(find.text(AppStrings.napCancelConfirmDismiss));
    await tester.pumpAndSettle();

    expect(await repository.runningNap(), isNotNull);
    expect(find.text(AppStrings.napStartButton), findsNothing);

    await tester.tap(find.text(AppStrings.napCancelButton).first);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, AppStrings.napCancelButton),
    ));
    await tester.pumpAndSettle();

    expect(await repository.runningNap(), isNull);
    expect(find.text(AppStrings.napStartButton), findsOneWidget);
  });
}
