import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/app.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/today_screen.dart';
import 'package:sheket/ui/strings.dart';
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

Widget _wrap(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('he'),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: Directionality(textDirection: TextDirection.rtl, child: child),
    ),
  );
}

/// The big duration counter is the only "9:12" text rendered at displayLarge's
/// 60px size; the week strip repeats the same string at a smaller size.
final Finder _counterFinder = find.byWidgetPredicate(
  (widget) => widget is Text && widget.data == '9:12' && widget.style?.fontSize == 60,
);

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

  testWidgets('today screen renders the final counter and skips the fade-in wrapper when animations are disabled', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(
      TodayScreen(repository: repository, usageSource: FakeUsageSource()),
      disableAnimations: true,
    ));

    // Flush the repository's async load without settling, to catch the
    // screen's very first rendered frame once the data arrives.
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }

    expect(_counterFinder, findsOneWidget);
    expect(find.byType(Opacity), findsNothing);

    // Drain the week strip's (otherwise pointless, under reduced motion)
    // stagger timers so none are left pending when the test tears down.
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('counter reaches its final value once the animation settles', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();

    expect(_counterFinder, findsOneWidget);
  });

  testWidgets('switching tabs keeps the other tabs alive instead of rebuilding the app', (tester) async {
    await tester.pumpWidget(SheketApp(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
    ));
    await tester.pumpAndSettle();

    // The inactive tabs are kept offstage (not removed), so look them up
    // without skipping offstage widgets.
    final todayFinder = find.byType(TodayScreen, skipOffstage: false);
    final todayState = tester.state(todayFinder);

    await tester.tap(find.text(AppStrings.navCharts));
    await tester.pumpAndSettle();

    expect(todayFinder, findsOneWidget);
    expect(tester.state(todayFinder), same(todayState));
  });
}
