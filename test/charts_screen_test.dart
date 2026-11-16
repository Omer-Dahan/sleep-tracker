import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/charts_screen.dart';
import 'package:sheket/ui/strings.dart';
import 'package:sheket/ui/theme/app_theme.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('he'),
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  );
}

Future<InMemoryNightRepository> _repositoryWithOldNights() async {
  final repository = InMemoryNightRepository();
  final today = DateTime.now();
  for (final daysAgo in [10, 12, 14]) {
    final day = DateTime(today.year, today.month, today.day).subtract(Duration(days: daysAgo));
    await repository.upsertNight(
      start: day.subtract(const Duration(hours: 2)),
      end: day.add(const Duration(hours: 7)),
      awakenings: 1,
    );
  }
  return repository;
}

void main() {
  testWidgets('sparse week shows explanation instead of a 0:00 average, month shows average', (tester) async {
    final repository = await _repositoryWithOldNights();
    await tester.pumpWidget(_wrap(ChartsScreen(repository: repository)));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.chartsRangeSparse), findsOneWidget);
    expect(find.text('0:00'), findsNothing);
    expect(find.text(AppStrings.chartsAverageDuration), findsNothing);

    await tester.tap(find.text(AppStrings.chartsRangeMonth));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.chartsAverageDuration), findsOneWidget);
    expect(find.text(AppStrings.chartsRangeSparse), findsNothing);
  });

  testWidgets('a single night still shows the full-screen placeholder', (tester) async {
    final repository = InMemoryNightRepository();
    final today = DateTime.now();
    await repository.upsertNight(
      start: today.subtract(const Duration(hours: 2)),
      end: today.add(const Duration(hours: 7)),
      awakenings: 0,
    );
    await tester.pumpWidget(_wrap(ChartsScreen(repository: repository)));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.chartsPlaceholder), findsOneWidget);
  });
}
