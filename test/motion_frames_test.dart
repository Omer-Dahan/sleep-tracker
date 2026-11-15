@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/charts_screen.dart';
import 'package:sheket/ui/screens/night_screen.dart';
import 'package:sheket/ui/screens/today_screen.dart';
import 'package:sheket/ui/theme/app_theme.dart';

Future<InMemoryNightRepository> _seededRepository() async {
  final repository = InMemoryNightRepository();
  final today = DateTime.now();
  for (var i = 6; i >= 0; i--) {
    final day = DateTime(today.year, today.month, today.day).subtract(Duration(days: i));
    await repository.upsertNight(
      start: day.subtract(const Duration(hours: 2, minutes: 20)),
      end: day.add(const Duration(hours: 6, minutes: 52)),
      awakenings: 1,
    );
  }
  return repository;
}

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('he'),
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  );
}

Future<void> _loadRealFonts() async {
  final frankRuhlLibre = FontLoader('FrankRuhlLibre');
  frankRuhlLibre.addFont(rootBundle.load('assets/fonts/FrankRuhlLibre-Variable.ttf'));
  await frankRuhlLibre.load();

  final heebo = FontLoader('Heebo');
  heebo.addFont(rootBundle.load('assets/fonts/Heebo-Variable.ttf'));
  await heebo.load();
}

// Renders goldens at a real phone's logical/physical size so the frames show
// true layout and the bundled Hebrew typefaces instead of the test fallback font.
Future<void> _usePhoneSizeAndRealFonts(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(360, 800));
  tester.view.devicePixelRatio = 3.0;
  tester.view.physicalSize = const Size(1080, 2400);
  addTearDown(() async {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
    await tester.binding.setSurfaceSize(null);
  });
  await _loadRealFonts();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => call.method == 'initialize' ? true : null,
    );
    SharedPreferences.setMockInitialValues({});
  });

  // These capture PNGs of the entrance/drag motion at a few moments for a
  // human to eyeball, not a pixel-diff regression gate; `autoUpdateGoldenFiles`
  // (set by `flutter test --update-goldens`) is what actually runs them,
  // since without it there is nothing meaningful to compare against.
  testWidgets(
    'today screen entrance animation frames',
    (tester) async {
      await _usePhoneSizeAndRealFonts(tester);
      final repository = await _seededRepository();
      await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));

      // Flush the repository's async load before the animation clock starts.
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t000.png'));

      await tester.pump(const Duration(milliseconds: 150));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t150.png'));

      await tester.pump(const Duration(milliseconds: 250));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t400.png'));

      await tester.pump(const Duration(milliseconds: 500));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t900.png'));
    },
    skip: !autoUpdateGoldenFiles,
  );

  testWidgets(
    'charts screen entrance animation frames',
    (tester) async {
      await _usePhoneSizeAndRealFonts(tester);
      final repository = await _seededRepository();
      await tester.pumpWidget(_wrap(ChartsScreen(repository: repository)));

      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/charts_t000.png'));

      await tester.pump(const Duration(milliseconds: 400));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/charts_t400.png'));
    },
    skip: !autoUpdateGoldenFiles,
  );

  testWidgets(
    'night screen handle mid-drag frame',
    (tester) async {
      await _usePhoneSizeAndRealFonts(tester);
      final repository = InMemoryNightRepository();
      final night = await repository.upsertNight(
        start: DateTime(2026, 1, 1, 23).toUtc(),
        end: DateTime(2026, 1, 2, 6).toUtc(),
        awakenings: 1,
      );
      await tester.pumpWidget(_wrap(NightScreen(night: night, repository: repository)));
      await tester.pumpAndSettle();

      final handle = find
          .byWidgetPredicate((widget) => widget is GestureDetector && widget.onHorizontalDragStart != null)
          .first;
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(const Offset(12, 0));
      await tester.pump();

      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/night_dragging.png'));

      await gesture.up();
      await tester.pumpAndSettle();
    },
    skip: !autoUpdateGoldenFiles,
  );
}
