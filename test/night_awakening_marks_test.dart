import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/night_screen.dart';

Future<List<double>> _paintedAwakeningFractions(WidgetTester tester) async {
  await tester.pumpAndSettle();
  final painter = tester
      .widget<CustomPaint>(
        find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.painter.runtimeType.toString() == '_TimelinePainter',
        ),
      )
      .painter as dynamic;
  return List<double>.from(painter.awakeningFractions as List);
}

void main() {
  testWidgets(
    'a night with zero awakenings draws no mark and a night with two draws two',
    (tester) async {
      final start = DateTime(2026, 1, 1, 23).toUtc();
      final end = DateTime(2026, 1, 2, 7).toUtc();

      final zeroRepository = InMemoryNightRepository();
      final zeroNight = await zeroRepository.upsertNight(
        start: start,
        end: end,
        awakenings: 0,
        segments: [NightSegment(startUtc: start, endUtc: end)],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: NightScreen(
            key: const ValueKey('zero'),
            night: zeroNight,
            repository: zeroRepository,
          ),
        ),
      );
      expect(await _paintedAwakeningFractions(tester), isEmpty);

      final wake1 = start.add(const Duration(hours: 2));
      final sleep2 = wake1.add(const Duration(minutes: 5));
      final wake2 = sleep2.add(const Duration(hours: 2));
      final sleep3 = wake2.add(const Duration(minutes: 5));

      final twoRepository = InMemoryNightRepository();
      final twoNight = await twoRepository.upsertNight(
        start: start,
        end: end,
        awakenings: 2,
        segments: [
          NightSegment(startUtc: start, endUtc: wake1),
          NightSegment(startUtc: sleep2, endUtc: wake2),
          NightSegment(startUtc: sleep3, endUtc: end),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: NightScreen(
            key: const ValueKey('two'),
            night: twoNight,
            repository: twoRepository,
          ),
        ),
      );
      expect(await _paintedAwakeningFractions(tester), hasLength(2));
    },
  );
}
