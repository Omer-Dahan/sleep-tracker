import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/core/models.dart';
import 'package:sheket/core/sleep_algorithm.dart';

ScreenEvent _off(DateTime t) => ScreenEvent(type: ScreenEventType.screenNonInteractive, timestamp: t);
ScreenEvent _on(DateTime t) => ScreenEvent(type: ScreenEventType.screenInteractive, timestamp: t);

void main() {
  group('findSleepWindow', () {
    test('a normal night produces a single sleep window', () {
      final start = DateTime(2026, 1, 1, 23, 0);
      final end = DateTime(2026, 1, 2, 6, 30);
      final window = findSleepWindow([_off(start), _on(end)]);

      expect(window, isNotNull);
      expect(window!.start, start);
      expect(window.end, end);
      expect(window.duration, const Duration(hours: 7, minutes: 30));
    });

    test('a 4 minute awakening does not split the window', () {
      final start = DateTime(2026, 1, 1, 23, 0);
      final wakeAt = DateTime(2026, 1, 2, 2, 0);
      final backToSleepAt = wakeAt.add(const Duration(minutes: 4));
      final end = DateTime(2026, 1, 2, 7, 0);

      final window = findSleepWindow([
        _off(start),
        _on(wakeAt),
        _off(backToSleepAt),
        _on(end),
      ]);

      expect(window, isNotNull);
      expect(window!.start, start);
      expect(window.end, end);
    });

    test('a 35 minute use splits and the longer of two valid segments wins', () {
      final start = DateTime(2026, 1, 1, 21, 0);
      final wakeAt = DateTime(2026, 1, 2, 0, 0);
      final backToSleepAt = wakeAt.add(const Duration(minutes: 35));
      final end = DateTime(2026, 1, 2, 6, 0);

      final window = findSleepWindow([
        _off(start),
        _on(wakeAt),
        _off(backToSleepAt),
        _on(end),
      ]);

      // Segment 1: 21:00 -> 00:00 (3h) — valid.
      // Segment 2: 00:35 -> 06:00 (5h25m) — valid and longer.
      expect(window, isNotNull);
      expect(window!.start, backToSleepAt);
      expect(window.end, end);
      expect(window.duration, const Duration(hours: 5, minutes: 25));
    });

    test('no candidate at all returns null', () {
      final start = DateTime(2026, 1, 1, 13, 0);
      final end = DateTime(2026, 1, 1, 14, 0);
      final window = findSleepWindow([_off(start), _on(end)]);

      expect(window, isNull);
    });

    test('several candidates: the longest wins', () {
      final shortStart = DateTime(2026, 1, 1, 22, 0);
      final shortEnd = DateTime(2026, 1, 2, 2, 0);
      final longStart = DateTime(2026, 1, 2, 21, 0);
      final longEnd = DateTime(2026, 1, 3, 6, 0);

      final window = findSleepWindow([
        _off(shortStart),
        _on(shortEnd),
        _off(longStart),
        _on(longEnd),
      ]);

      expect(window, isNotNull);
      expect(window!.start, longStart);
      expect(window.end, longEnd);
      expect(window.duration, const Duration(hours: 9));
    });

    test('a window starting at 02:30 is accepted', () {
      final start = DateTime(2026, 1, 2, 2, 30);
      final end = DateTime(2026, 1, 2, 7, 0);
      final window = findSleepWindow([_off(start), _on(end)]);

      expect(window, isNotNull);
      expect(window!.start, start);
      expect(window.duration, const Duration(hours: 4, minutes: 30));
    });

    test('a 2h50m gap is rejected for being under the 3 hour minimum', () {
      final start = DateTime(2026, 1, 1, 23, 0);
      final end = start.add(const Duration(hours: 2, minutes: 50));
      final window = findSleepWindow([_off(start), _on(end)]);

      expect(window, isNull);
    });
  });
}
