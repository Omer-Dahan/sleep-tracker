import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/app.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/nap_screen.dart';
import 'package:sheket/ui/screens/settings_screen.dart';
import 'package:sheket/ui/screens/today_screen.dart';
import 'package:sheket/ui/strings.dart';
import 'package:sheket/ui/theme/tokens.dart';

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.text(AppStrings.navSettings));
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String current, String choice) async {
  await tester.tap(find.text(current));
  await tester.pumpAndSettle();
  await tester.tap(find.text(choice).last);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async => call.method == 'initialize' ? true : null,
        );
  });

  SheketApp app(
    InMemoryNightRepository repository, {
    DateTime Function()? now,
  }) {
    return SheketApp(
      usageSource: FakeUsageSource(),
      nightRepository: repository,
      napRepository: InMemoryNapRepository(),
      now: now ?? DateTime.now,
    );
  }

  testWidgets('appearance choices update and persist the root theme', (
    tester,
  ) async {
    final repository = InMemoryNightRepository();
    await tester.pumpWidget(app(repository));
    await tester.pumpAndSettle();
    await _openSettings(tester);
    final settings = find.byType(SettingsScreen);
    ThemeData theme() => Theme.of(tester.element(settings));

    await _choose(tester, 'בהיר', 'כהה');
    expect(theme().brightness, Brightness.dark);
    await _choose(tester, 'כהה', 'בהיר');
    expect(theme().brightness, Brightness.light);
    await _choose(tester, 'טרקוטה', 'אורן');
    expect(theme().colorScheme.primary, const Color(0xFF3F6659));
    expect(theme().scaffoldBackgroundColor, AppColorsLight.paper);
    expect(theme().colorScheme.onSurface, AppColorsLight.ink);
    expect(theme().appBarTheme.titleTextStyle?.fontFamily, AppFonts.heading);
    await _choose(tester, 'Frank Ruhl Libre', 'Heebo');
    expect(theme().appBarTheme.titleTextStyle?.fontFamily, AppFonts.body);
    expect(theme().textTheme.titleLarge?.fontFamily, AppFonts.body);
    expect(theme().textTheme.bodyMedium?.fontFamily, AppFonts.body);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app(repository));
    await tester.pumpAndSettle();
    await _openSettings(tester);
    expect(theme().colorScheme.primary, const Color(0xFF3F6659));
    expect(theme().textTheme.titleLarge?.fontFamily, AppFonts.body);
  });

  testWidgets('large text fits Today and Settings at 360 by 800', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = InMemoryNightRepository();
    final now = DateTime.now();
    await repository.upsertNight(
      start: now.subtract(const Duration(hours: 8)),
      end: now,
      awakenings: 2,
    );
    await tester.pumpWidget(app(repository));
    await tester.pumpAndSettle();
    await _openSettings(tester);
    await _choose(tester, 'רגיל', 'גדול');
    final settings = find.byType(SettingsScreen);
    expect(
      MediaQuery.textScalerOf(tester.element(settings)).scale(100),
      closeTo(115, 0.01),
    );
    final settingsList = find.descendant(
      of: settings,
      matching: find.byType(ListView),
    );
    await tester.drag(settingsList, const Offset(0, -550));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text(AppStrings.navToday));
    await tester.pumpAndSettle();
    final today = find.byType(TodayScreen);
    expect(find.text(AppStrings.todayLastNightTitle), findsOneWidget);
    expect(
      MediaQuery.textScalerOf(tester.element(today)).scale(100),
      closeTo(115, 0.01),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('scheduled mode switches at 21:00 and 07:00', (tester) async {
    var now = DateTime(2026, 11, 19, 20, 59, 59);
    await tester.pumpWidget(app(InMemoryNightRepository(), now: () => now));
    await tester.pumpAndSettle();
    await _openSettings(tester);
    await _choose(tester, 'בהיר', 'לפי השעה');

    Brightness brightness() =>
        Theme.of(tester.element(find.byType(SettingsScreen))).brightness;

    expect(brightness(), Brightness.light);
    now = DateTime(2026, 11, 19, 21);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);

    now = DateTime(2026, 11, 20, 7);
    await tester.pump(const Duration(hours: 10));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
