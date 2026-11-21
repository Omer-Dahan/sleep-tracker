import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/core/nap.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/charts_screen.dart';
import 'package:sheket/ui/screens/nap_screen.dart';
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

  testWidgets('chart painters do not request a repaint for identical data', (tester) async {
    Future<InMemoryNightRepository> buildRepository() async {
      final repository = InMemoryNightRepository();
      final today = DateTime.now();
      for (final daysAgo in [1, 3, 5]) {
        final day = DateTime(today.year, today.month, today.day).subtract(Duration(days: daysAgo));
        await repository.upsertNight(
          start: day.subtract(const Duration(hours: 2)),
          end: day.add(const Duration(hours: 7)),
          awakenings: 1,
        );
      }
      return repository;
    }

    List<CustomPainter> chartPainters() {
      return tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((widget) => widget.painter)
          .whereType<CustomPainter>()
          .where((painter) =>
              painter.runtimeType.toString() == '_BarChartPainter' ||
              painter.runtimeType.toString() == '_ScatterChartPainter')
          .toList();
    }

    await tester.pumpWidget(_wrap(ChartsScreen(repository: await buildRepository())));
    await tester.pumpAndSettle();
    final oldPainters = chartPainters();

    await tester.pumpWidget(_wrap(ChartsScreen(repository: await buildRepository())));
    await tester.pumpAndSettle();
    final newPainters = chartPainters();

    expect(oldPainters.length, 2);
    expect(newPainters.length, oldPainters.length);
    for (var i = 0; i < oldPainters.length; i++) {
      expect(
        newPainters[i].shouldRepaint(oldPainters[i]),
        isFalse,
        reason: '${newPainters[i].runtimeType} should not repaint for identical data',
      );
    }
  });

  test('a completed nap draws taller and fully opaque than a cancelled one', () {
    final completedHeight = napBarHeightFor(20);
    final cancelledHeight = napBarHeightFor(45);

    expect(completedHeight, greaterThan(0));
    expect(cancelledHeight, greaterThan(completedHeight));
    expect(napOpacityFor(NapStatus.completed), 1.0);
    expect(napOpacityFor(NapStatus.cancelled), 0.45);
  });

  test('a nap longer than the cap still clamps to the max bar height', () {
    expect(napBarHeightFor(200), napBarHeightFor(90));
  });

  test('hourOfEveningFor maps evening and post-midnight times onto the same axis', () {
    expect(hourOfEveningFor(DateTime(2024, 1, 1, 18, 0)), 0.0);
    expect(hourOfEveningFor(DateTime(2024, 1, 2, 0, 0)), 6.0);
    expect(hourOfEveningFor(DateTime(2024, 1, 2, 8, 0)), 14.0);
  });

  testWidgets('nap legend appears only when a nap is in the visible range', (tester) async {
    final repository = InMemoryNightRepository();
    final today = DateTime.now();
    for (final daysAgo in [1, 3, 5]) {
      final day = DateTime(today.year, today.month, today.day).subtract(Duration(days: daysAgo));
      await repository.upsertNight(
        start: day.subtract(const Duration(hours: 2)),
        end: day.add(const Duration(hours: 7)),
        awakenings: 1,
      );
    }

    await tester.pumpWidget(_wrap(ChartsScreen(repository: repository, napRepository: InMemoryNapRepository())));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.chartsNapLegend), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    final napRepository = InMemoryNapRepository();
    final napStart = DateTime.now().subtract(const Duration(days: 1, hours: 1));
    await napRepository.startNap(start: napStart, plannedMinutes: 20, ringAt: napStart.add(const Duration(minutes: 20)));
    final nap = await napRepository.runningNap();
    await napRepository.completeNap(nap!.id!, napStart.add(const Duration(minutes: 20)));
    final cancelStart = DateTime.now().subtract(const Duration(days: 3, hours: 1));
    await napRepository.startNap(
      start: cancelStart,
      plannedMinutes: 45,
      ringAt: cancelStart.add(const Duration(minutes: 45)),
    );
    final cancelledNap = await napRepository.runningNap();
    await napRepository.cancelNap(cancelledNap!.id!, cancelStart.add(const Duration(minutes: 45)));

    await tester.pumpWidget(_wrap(ChartsScreen(repository: repository, napRepository: napRepository)));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.chartsNapLegend), findsOneWidget);
  });
}
