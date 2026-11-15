import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/night_screen.dart';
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

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('he'),
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  );
}

void main() {
  testWidgets('tapping the last-night card on the today screen opens the night screen', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.todayLastNightTitle));
    await tester.pumpAndSettle();

    expect(find.byType(NightScreen), findsOneWidget);
  });
}
