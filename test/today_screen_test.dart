import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      awakenings: i == 0 ? 2 : 1,
    );
  }
  return repository;
}

Widget _wrap(Widget child, {ThemeData? theme}) {
  return MaterialApp(
    theme: theme ?? AppTheme.light(),
    locale: const Locale('he'),
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('shows loading indicator before data arrives', (tester) async {
    final repository = InMemoryNightRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('shows empty state when there is no night yet', (tester) async {
    final repository = InMemoryNightRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.todayPlaceholder), findsOneWidget);
  });

  testWidgets('renders seeded data with duration, summary line and week strip', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();

    expect(find.textContaining('·'), findsAtLeastNWidgets(1));
    expect(find.textContaining('עד'), findsAtLeastNWidgets(1));
    expect(find.text(AppStrings.todaySleepDuration), findsOneWidget);
    expect(find.text(AppStrings.todayLastNightTitle), findsOneWidget);
    expect(find.text(AppStrings.todayDragHint), findsOneWidget);
  });

  testWidgets('renders seeded data in dark theme', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource()), theme: AppTheme.dark()));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.todaySleepDuration), findsOneWidget);
  });
}
