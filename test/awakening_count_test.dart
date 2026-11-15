import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/core/models.dart';
import 'package:sheket/core/sleep_algorithm.dart';
import 'package:sheket/data/night_repository.dart';

ScreenEvent _off(DateTime t) => ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: t);
ScreenEvent _on(DateTime t) => ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: t);

void main() {
  group('countAwakenings', () {
    test('a clean night counts 0', () {
      final start = DateTime(2026, 1, 1, 23, 0);
      final end = DateTime(2026, 1, 2, 6, 30);
      final window = SleepWindow(start: start, end: end);

      expect(countAwakenings([], window), 0);
    });

    test('one 3 minute wake-up made of four events counts as 1', () {
      final start = DateTime(2026, 1, 1, 23, 0);
      final wakeAt = DateTime(2026, 1, 2, 2, 0);
      final end = DateTime(2026, 1, 2, 6, 30);
      final window = SleepWindow(start: start, end: end);

      // Consecutive SCREEN_INTERACTIVE events (e.g. the screen waking again
      // before timing out) extend the same run instead of starting a new one.
      final events = [
        _on(wakeAt),
        _on(wakeAt.add(const Duration(minutes: 1))),
        _on(wakeAt.add(const Duration(minutes: 2))),
        _off(wakeAt.add(const Duration(minutes: 3))),
      ];

      expect(countAwakenings(events, window), 1);
    });

    test('two separate wake-ups count as 2', () {
      final start = DateTime(2026, 1, 1, 23, 0);
      final end = DateTime(2026, 1, 2, 6, 30);
      final window = SleepWindow(start: start, end: end);

      final firstWake = DateTime(2026, 1, 2, 1, 0);
      final secondWake = DateTime(2026, 1, 2, 4, 0);

      final events = [
        _on(firstWake),
        _off(firstWake.add(const Duration(minutes: 2))),
        _on(secondWake),
        _off(secondWake.add(const Duration(minutes: 5))),
      ];

      expect(countAwakenings(events, window), 2);
    });

    test('a 26 minute use does not count as an awakening', () {
      final start = DateTime(2026, 1, 1, 23, 0);
      final end = DateTime(2026, 1, 2, 6, 30);
      final window = SleepWindow(start: start, end: end);

      final useStart = DateTime(2026, 1, 2, 3, 0);

      final events = [
        _on(useStart),
        _off(useStart.add(const Duration(minutes: 26))),
      ];

      expect(countAwakenings(events, window), 0);
    });

    test('a run left open by a missing trailing screen-off is not counted', () {
      final start = DateTime(2026, 1, 1, 23, 0);
      final end = DateTime(2026, 1, 2, 6, 30);
      final window = SleepWindow(start: start, end: end);

      final events = [_on(DateTime(2026, 1, 2, 5, 0))];

      expect(countAwakenings(events, window), 0);
    });
  });
}
