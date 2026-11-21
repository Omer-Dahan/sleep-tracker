@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/app.dart';
import 'package:sheket/core/models.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/demo_seed.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/nap_screen.dart';
import 'package:sheket/ui/strings.dart';

/// Grants the usage permission but never surfaces events, so pumping
/// [SheketApp] exercises its real sync path without that sync overwriting
/// the demo-seeded nights the frames are meant to show.
class _NoEventsUsageSource implements UsageSource {
  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> openPermissionSettings() async {}

  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async => const [];
}

Future<InMemoryNightRepository> _seededRepository() async {
  final repository = InMemoryNightRepository();
  await seedDemoData(repository);
  return repository;
}

Future<void> _loadRealFonts() async {
  final frankRuhlLibre = FontLoader('FrankRuhlLibre');
  frankRuhlLibre.addFont(rootBundle.load('assets/fonts/FrankRuhlLibre-Variable.ttf'));
  await frankRuhlLibre.load();

  final heebo = FontLoader('Heebo');
  heebo.addFont(rootBundle.load('assets/fonts/Heebo-Variable.ttf'));
  await heebo.load();

  // Bundled by the Flutter SDK under `uses-material-design: true`, at the
  // same asset key `flutter_tools` gives it when building the app: not
  // under `packages/flutter/...`, since this font is injected directly
  // into the root asset bundle rather than owned by the `flutter` package.
  final materialIcons = FontLoader('MaterialIcons');
  materialIcons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await materialIcons.load();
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
      await tester.pumpWidget(SheketApp(usageSource: _NoEventsUsageSource(), nightRepository: repository, napRepository: InMemoryNapRepository()));

      // Flush the permission gate, the app's own prepare step, and the
      // today screen's repository load, before the entrance animation
      // clock starts.
      for (var i = 0; i < 10; i++) {
        await tester.pump();
      }
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t000.png'));

      await tester.pump(const Duration(milliseconds: 120));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t120.png'));

      await tester.pump(const Duration(milliseconds: 30));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t150.png'));

      await tester.pump(const Duration(milliseconds: 250));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t400.png'));

      await tester.pump(const Duration(milliseconds: 500));
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_t900.png'));

      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/today_tend.png'));
    },
    skip: !autoUpdateGoldenFiles,
  );

  testWidgets(
    'charts screen entrance animation frames',
    (tester) async {
      await _usePhoneSizeAndRealFonts(tester);
      final repository = await _seededRepository();
      await tester.pumpWidget(SheketApp(usageSource: _NoEventsUsageSource(), nightRepository: repository, napRepository: InMemoryNapRepository()));
      await tester.pumpAndSettle();

      await tester.tap(find.text(AppStrings.navCharts));
      await tester.pump();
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
      final repository = await _seededRepository();
      await tester.pumpWidget(SheketApp(usageSource: _NoEventsUsageSource(), nightRepository: repository, napRepository: InMemoryNapRepository()));
      await tester.pumpAndSettle();

      final nightCard = find.byWidgetPredicate((widget) => widget is InkWell && widget.onTap != null).first;
      await tester.tap(nightCard);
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
