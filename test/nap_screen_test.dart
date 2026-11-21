import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/nap.dart';
import 'package:sheket/core/nap_alarm_channel.dart';
import 'package:sheket/core/nap_presets.dart';
import 'package:sheket/ui/screens/nap_screen.dart';
import 'package:sheket/ui/strings.dart';
import 'package:sheket/ui/theme/app_theme.dart';

const _channel = MethodChannel(napAlarmChannelName);
const _staleChannel = MethodChannel('sheket/nap_timer');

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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_staleChannel, null);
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

  testWidgets('arming only calls the shared channel, never the stale one', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    var staleCalled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _staleChannel,
      (call) async {
        staleCalled = true;
        return {'armed': true};
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => call.method == 'armNapTimer' ? {'armed': true} : {},
    );
    final repository = InMemoryNapRepository();
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napStartButton));
    await tester.pumpAndSettle();

    expect(staleCalled, isFalse);
    expect(await repository.runningNap(), isNotNull);
  });

  testWidgets('each native PlatformException reason gets its own Hebrew line', (tester) async {
    final cases = {
      'full_screen_denied': AppStrings.napArmFullScreenDenied,
      'exact_alarm_denied': AppStrings.napArmExactAlarmDenied,
      'notifications_disabled': AppStrings.napArmNotificationsDisabled,
      'foreground_required': AppStrings.napArmForegroundRequired,
    };

    for (final entry in cases.entries) {
      final now = DateTime(2026, 11, 21, 13, 0);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        (call) async => throw PlatformException(code: entry.key),
      );
      await tester.pumpWidget(
        _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(AppStrings.napStartButton));
      await tester.pumpAndSettle();

      expect(find.text(entry.value), findsOneWidget);
      expect(find.text(AppStrings.napArmUnavailable), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('an unrecognized PlatformException reason names the raw code', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => throw PlatformException(code: 'some_new_reason'),
    );
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napStartButton));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napArmUnknownReason('some_new_reason')), findsOneWidget);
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

  testWidgets('an ended state closes the row with the reported time', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    final endedAt = DateTime.utc(2026, 11, 21, 13, 21, 30);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => switch (call.method) {
        'armNapTimer' => {'armed': true},
        'napTimerState' => {
            'dismissed': true,
            'endedUtc': endedAt.millisecondsSinceEpoch,
          },
        _ => {},
      },
    );
    final repository = InMemoryNapRepository();
    final started = await repository.startNap(
      start: now,
      plannedMinutes: 20,
      ringAt: now.add(const Duration(minutes: 20)),
    );
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    final nap = (await repository.recentNaps(limit: 1)).single;
    expect(nap.id, started.id);
    expect(nap.status, NapStatus.completed);
    expect(nap.endedUtc, endedAt);
    expect(find.text(AppStrings.napStartButton), findsOneWidget);
  });

  testWidgets('a snoozed state keeps it running with the new ring time', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    final newRing = now.toUtc().add(const Duration(minutes: 25));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => switch (call.method) {
        'armNapTimer' => {'armed': true},
        'napTimerState' => {
            'snoozed': true,
            'ringUtc': newRing.millisecondsSinceEpoch,
          },
        _ => {},
      },
    );
    final repository = InMemoryNapRepository();
    final started = await repository.startNap(
      start: now,
      plannedMinutes: 20,
      ringAt: now.add(const Duration(minutes: 20)),
    );
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    final running = await repository.runningNap();
    expect(running, isNotNull);
    expect(running!.id, started.id);
    expect(running.ringUtc, newRing);
    expect(find.text(AppStrings.napCancelButton), findsOneWidget);
  });

  testWidgets('a cancelled state marks it cancelled', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => switch (call.method) {
        'armNapTimer' => {'armed': true},
        'napTimerState' => {'cancelled': true},
        _ => {},
      },
    );
    final repository = InMemoryNapRepository();
    final started = await repository.startNap(
      start: now,
      plannedMinutes: 20,
      ringAt: now.add(const Duration(minutes: 20)),
    );
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    final nap = (await repository.recentNaps(limit: 1)).single;
    expect(nap.id, started.id);
    expect(nap.status, NapStatus.cancelled);
    expect(find.text(AppStrings.napStartButton), findsOneWidget);
  });

  testWidgets('a stale row with no marker still closes at the ring time', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    final start = now.subtract(const Duration(hours: 2));
    final ringAt = start.add(const Duration(minutes: 20));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => call.method == 'napTimerState' ? {} : {'armed': true},
    );
    final repository = InMemoryNapRepository();
    await repository.startNap(start: start, plannedMinutes: 20, ringAt: ringAt);
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    final nap = (await repository.recentNaps(limit: 1)).single;
    expect(nap.status, NapStatus.completed);
    expect(nap.endedUtc, ringAt.toUtc());
    expect(find.text(AppStrings.napStartButton), findsOneWidget);
  });

  testWidgets('returning to resumed with a dismissed state closes the row and shows it', (
    tester,
  ) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    final endedAt = DateTime.utc(2026, 11, 21, 13, 21, 30);
    var dismissedOnNative = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => switch (call.method) {
        'armNapTimer' => {'armed': true},
        'napTimerState' => dismissedOnNative
            ? {'dismissed': true, 'endedUtc': endedAt.millisecondsSinceEpoch}
            : {},
        _ => {},
      },
    );
    final repository = InMemoryNapRepository();
    final started = await repository.startNap(
      start: now,
      plannedMinutes: 20,
      ringAt: now.add(const Duration(minutes: 20)),
    );
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.napCancelButton), findsOneWidget);

    dismissedOnNative = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    final nap = (await repository.recentNaps(limit: 1)).single;
    expect(nap.id, started.id);
    expect(nap.status, NapStatus.completed);
    expect(nap.endedUtc, endedAt);
    expect(find.text(AppStrings.napStartButton), findsOneWidget);
  });

  testWidgets('reconciling an already-closed nap does nothing', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => switch (call.method) {
        'armNapTimer' => {'armed': true},
        // Only fullScreenAllowed matters here: with no running nap, the
        // resume path's reconciliation never dereferences it.
        'napTimerState' => {'cancelled': true, 'fullScreenAllowed': true},
        _ => {},
      },
    );
    final repository = InMemoryNapRepository();
    final started = await repository.startNap(
      start: now,
      plannedMinutes: 20,
      ringAt: now.add(const Duration(minutes: 20)),
    );
    await repository.cancelNap(started.id!, now);
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    final before = (await repository.recentNaps(limit: 1)).single;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    final after = (await repository.recentNaps(limit: 1)).single;
    expect(after.status, before.status);
    expect(after.endedUtc, before.endedUtc);
    expect(find.text(AppStrings.napStartButton), findsOneWidget);
  });

  testWidgets('the countdown reaching zero shows the ringing state and stops at zero', (
    tester,
  ) async {
    var now = DateTime(2026, 11, 21, 13, 0);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async => switch (call.method) {
        'armNapTimer' => {'armed': true},
        'napTimerState' => {},
        _ => {},
      },
    );
    final repository = InMemoryNapRepository();
    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napStartButton));
    await tester.pumpAndSettle();

    now = now.add(const Duration(minutes: 20));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napRingingMessage), findsOneWidget);
    expect(find.text('00:00'), findsNothing);

    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napRingingMessage), findsOneWidget);
  });

  testWidgets('the edit sheet lists the default named presets', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napEditRemindersButton));
    await tester.pumpAndSettle();

    expect(find.text('תנומה קצרה'), findsOneWidget);
    expect(find.text('תנומה'), findsOneWidget);
    expect(find.text('תנומה ארוכה'), findsOneWidget);
    expect(find.text('מחזור שלם'), findsOneWidget);
  });

  testWidgets('adding a preset adds a new named row that appears as a chip', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napEditRemindersButton));
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napAddReminder));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napNewReminderName), findsOneWidget);

    await tester.tap(find.text(AppStrings.napDoneEditing));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ChoiceChip, '20'), findsNWidgets(2));
  });

  testWidgets('editing a preset name persists and is reflected in the sheet', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napEditRemindersButton));
    await tester.pumpAndSettle();

    await tester.tap(find.text('תנומה קצרה'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'תנומה חדשה');
    await tester.tap(find.text('שמירה'));
    await tester.pumpAndSettle();

    expect(find.text('תנומה חדשה'), findsOneWidget);
    expect(find.text('תנומה קצרה'), findsNothing);

    final prefs = await SharedPreferences.getInstance();
    final stored = await NapPresetStore.load(prefs);
    expect(stored.first.name, 'תנומה חדשה');
  });

  testWidgets('an empty name is rejected and the sheet stays open', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napEditRemindersButton));
    await tester.pumpAndSettle();

    await tester.tap(find.text('תנומה קצרה'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.text('שמירה'));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napPresetNameInvalid), findsOneWidget);
    expect(find.text(AppStrings.napAddReminder), findsOneWidget);
  });

  testWidgets('deleting a preset removes its row', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napEditRemindersButton));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();

    expect(find.text('תנומה קצרה'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    final stored = await NapPresetStore.load(prefs);
    expect(stored.length, 3);
  });

  testWidgets('deleting the last remaining preset is refused', (tester) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    SharedPreferences.setMockInitialValues({
      'nap_presets': '[{"name":"רק אחת","minutes":20}]',
    });
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napEditRemindersButton));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napPresetLastGuard), findsOneWidget);
    expect(find.text('רק אחת'), findsOneWidget);
  });

  testWidgets('corrupt JSON in prefs falls back to the defaults instead of an empty sheet', (
    tester,
  ) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    SharedPreferences.setMockInitialValues({'nap_presets': 'not valid json'});
    await tester.pumpWidget(
      _wrap(NapScreen(repository: InMemoryNapRepository(), now: () => now)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.napEditRemindersButton));
    await tester.pumpAndSettle();

    expect(find.text('תנומה קצרה'), findsOneWidget);
    expect(find.text('מחזור שלם'), findsOneWidget);
  });

  testWidgets('the recent list shows a status word for a completed, a cancelled and a running nap', (
    tester,
  ) async {
    final now = DateTime(2026, 11, 21, 13, 0);
    final repository = InMemoryNapRepository();

    final cancelled = await repository.startNap(
      start: now.subtract(const Duration(hours: 3)),
      plannedMinutes: 20,
      ringAt: now.subtract(const Duration(hours: 2, minutes: 40)),
    );
    await repository.cancelNap(cancelled.id!, now.subtract(const Duration(hours: 2, minutes: 50)));

    final completed = await repository.startNap(
      start: now.subtract(const Duration(hours: 2)),
      plannedMinutes: 20,
      ringAt: now.subtract(const Duration(hours: 1, minutes: 40)),
    );
    await repository.completeNap(completed.id!, now.subtract(const Duration(hours: 1, minutes: 35)));

    await repository.startNap(
      start: now,
      plannedMinutes: 20,
      ringAt: now.add(const Duration(minutes: 20)),
    );

    await tester.pumpWidget(_wrap(NapScreen(repository: repository, now: () => now)));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.napStatusCancelled), findsOneWidget);
    expect(find.text(AppStrings.napStatusCompleted), findsOneWidget);
    expect(find.text(AppStrings.napStatusRunning), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
