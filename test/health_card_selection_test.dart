import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/core/health_card_selection.dart';
import 'package:sheket/data/night_repository.dart';

Future<Night> _night({
  required DateTime start,
  required Duration duration,
  required int awakenings,
}) async {
  final repository = InMemoryNightRepository();
  return repository.upsertNight(
    start: start,
    end: start.add(duration),
    awakenings: awakenings,
  );
}

Future<Night> _nightAt(DateTime start, {Duration duration = const Duration(hours: 8), int awakenings = 0}) =>
    _night(start: start, duration: duration, awakenings: awakenings);

void main() {
  group('bedtimeMinutesOnNightAxis', () {
    test('00:30 local is 1470', () {
      final start = DateTime(2024, 1, 2, 0, 30);
      expect(bedtimeMinutesOnNightAxis(start), 24 * 60 + 30);
    });
  });

  group('selectHealthCards', () {
    test('6h40 night gives fixedWakeTime first', () async {
      final night = await _nightAt(DateTime(2024, 1, 1, 23, 0), duration: const Duration(hours: 6, minutes: 40));
      final result = selectHealthCards(night: night, week: [night]);
      expect(result, [HealthCard.fixedWakeTime]);
    });

    test('9h night with 4 awakenings gives caffeineCutoff and eveningLight', () async {
      final night = await _nightAt(
        DateTime(2024, 1, 1, 23, 0),
        duration: const Duration(hours: 9),
        awakenings: 4,
      );
      final result = selectHealthCards(night: night, week: [night]);
      expect(result, [HealthCard.caffeineCutoff, HealthCard.eveningLight]);
    });

    test('short night plus 4 awakenings gives fixedWakeTime and caffeineCutoff', () async {
      final night = await _nightAt(
        DateTime(2024, 1, 1, 23, 0),
        duration: const Duration(hours: 6, minutes: 40),
        awakenings: 4,
      );
      final result = selectHealthCards(night: night, week: [night]);
      expect(result, [HealthCard.fixedWakeTime, HealthCard.caffeineCutoff]);
    });

    test('bedtimes 23:30, 00:30, 01:30 over a 3-night week fire eveningAnchor', () async {
      final n1 = await _nightAt(DateTime(2024, 1, 1, 23, 30));
      final n2 = await _nightAt(DateTime(2024, 1, 2, 0, 30));
      final n3 = await _nightAt(DateTime(2024, 1, 3, 1, 30));
      final week = [n1, n2, n3];
      final result = selectHealthCards(night: n3, week: week);
      expect(result, [HealthCard.eveningAnchor]);
    });

    test('bedtimes 23:30, 23:50, 00:10 do not fire eveningAnchor', () async {
      final n1 = await _nightAt(DateTime(2024, 1, 1, 23, 30));
      final n2 = await _nightAt(DateTime(2024, 1, 2, 23, 50));
      final n3 = await _nightAt(DateTime(2024, 1, 3, 0, 10));
      final week = [n1, n2, n3];
      final result = selectHealthCards(night: n3, week: week);
      expect(result, isNot(contains(HealthCard.eveningAnchor)));
    });

    test('2-night week with a 9h calm night returns empty', () async {
      final n1 = await _nightAt(DateTime(2024, 1, 1, 23, 0), duration: const Duration(hours: 9));
      final n2 = await _nightAt(DateTime(2024, 1, 2, 23, 0), duration: const Duration(hours: 9));
      final week = [n1, n2];
      final result = selectHealthCards(night: n2, week: week);
      expect(result, isEmpty);
    });

    test('5-night calm week returns keepRhythm', () async {
      final week = <Night>[];
      for (var i = 0; i < 5; i++) {
        week.add(await _nightAt(DateTime(2024, 1, 1 + i, 23, 0), duration: const Duration(hours: 9)));
      }
      final result = selectHealthCards(night: week.last, week: week);
      expect(result, [HealthCard.keepRhythm]);
    });

    test('a week with mostly short nights adds napLength', () async {
      final week = <Night>[
        await _nightAt(DateTime(2024, 1, 1, 23, 0), duration: const Duration(hours: 6)),
        await _nightAt(DateTime(2024, 1, 2, 23, 0), duration: const Duration(hours: 6)),
        await _nightAt(DateTime(2024, 1, 3, 23, 0), duration: const Duration(hours: 6)),
      ];
      final result = selectHealthCards(night: week.last, week: week);
      expect(result, contains(HealthCard.napLength));
    });

    test('a calm week with no short nights does not add napLength', () async {
      final week = <Night>[
        await _nightAt(DateTime(2024, 1, 1, 23, 0), duration: const Duration(hours: 9)),
        await _nightAt(DateTime(2024, 1, 2, 23, 0), duration: const Duration(hours: 9)),
        await _nightAt(DateTime(2024, 1, 3, 23, 0), duration: const Duration(hours: 9)),
      ];
      final result = selectHealthCards(night: week.last, week: week);
      expect(result, isNot(contains(HealthCard.napLength)));
    });

    test('a week with a high average of awakenings adds roomTemperature', () async {
      final week = <Night>[
        await _nightAt(DateTime(2024, 1, 1, 23, 0), duration: const Duration(hours: 9), awakenings: 3),
        await _nightAt(DateTime(2024, 1, 2, 23, 0), duration: const Duration(hours: 9), awakenings: 3),
        await _nightAt(DateTime(2024, 1, 3, 23, 0), duration: const Duration(hours: 9), awakenings: 3),
      ];
      final result = selectHealthCards(night: week.last, week: week);
      expect(result, contains(HealthCard.roomTemperature));
    });

    test('a week with a low average of awakenings does not add roomTemperature', () async {
      final week = <Night>[
        await _nightAt(DateTime(2024, 1, 1, 23, 0), duration: const Duration(hours: 9)),
        await _nightAt(DateTime(2024, 1, 2, 23, 0), duration: const Duration(hours: 9)),
        await _nightAt(DateTime(2024, 1, 3, 23, 0), duration: const Duration(hours: 9)),
      ];
      final result = selectHealthCards(night: week.last, week: week);
      expect(result, isNot(contains(HealthCard.roomTemperature)));
    });

    test('unstable bedtime plus awakenings adds alcohol', () async {
      final n1 = await _nightAt(DateTime(2024, 1, 1, 23, 30));
      final n2 = await _nightAt(DateTime(2024, 1, 2, 0, 30));
      final n3 = await _nightAt(DateTime(2024, 1, 3, 1, 30), awakenings: 2);
      final week = [n1, n2, n3];
      final result = selectHealthCards(night: n3, week: week);
      expect(result, contains(HealthCard.alcohol));
    });

    test('unstable bedtime without extra awakenings does not add alcohol', () async {
      final n1 = await _nightAt(DateTime(2024, 1, 1, 23, 30));
      final n2 = await _nightAt(DateTime(2024, 1, 2, 0, 30));
      final n3 = await _nightAt(DateTime(2024, 1, 3, 1, 30));
      final week = [n1, n2, n3];
      final result = selectHealthCards(night: n3, week: week);
      expect(result, isNot(contains(HealthCard.alcohol)));
    });

    test('severe awakenings adds screens and exerciseTiming', () async {
      final night = await _nightAt(DateTime(2024, 1, 1, 23, 0), awakenings: 6);
      final result = selectHealthCards(night: night, week: [night]);
      expect(result, containsAll([HealthCard.screens, HealthCard.exerciseTiming]));
    });

    test('a night with no data for weekly patterns never shows history-based cards', () async {
      final night = await _nightAt(DateTime(2024, 1, 1, 23, 0), duration: const Duration(hours: 9));
      final result = selectHealthCards(night: night, week: [night]);
      expect(result, isEmpty);
    });
  });
}
