import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/core/sensor_motion.dart';
import 'package:sheket/core/sensor_source.dart';

void main() {
  final start = DateTime.utc(2026, 1, 2, 23);
  final end = DateTime.utc(2026, 1, 3, 7); // 8 hour window

  test('no sensor events at all is reported as no coverage, not stillness', () {
    final motion = sensorMotionInWindow([], start, end);
    expect(motion.hasCoverage, isFalse);
    expect(motion.hasMeaningfulMotion, isFalse);
    expect(motion.stillFraction, 1.0);
  });

  test('a short waking segment inside an otherwise still window is meaningful motion', () {
    final wakeStart = start.add(const Duration(hours: 2));
    final wakeEnd = wakeStart.add(const Duration(minutes: 20));
    final motion = sensorMotionInWindow([
      SleepSegmentEvent(startUtc: start, endUtc: wakeStart, status: 1),
      SleepSegmentEvent(startUtc: wakeStart, endUtc: wakeEnd, status: 2),
      SleepSegmentEvent(startUtc: wakeEnd, endUtc: end, status: 1),
    ], start, end);

    expect(motion.hasCoverage, isTrue);
    expect(motion.hasMeaningfulMotion, isTrue);
    expect(motion.motionStretchCount, 1);
    expect(motion.stillFraction, closeTo(1 - (20 / 480), 0.001));
  });

  test('a window that is 70% motion has a still fraction below half', () {
    final motionEnd = start.add(const Duration(hours: 5, minutes: 36)); // 70% of 8h
    final motion = sensorMotionInWindow([
      SleepSegmentEvent(startUtc: start, endUtc: motionEnd, status: 2),
      SleepSegmentEvent(startUtc: motionEnd, endUtc: end, status: 1),
    ], start, end);

    expect(motion.hasCoverage, isTrue);
    expect(motion.stillFraction, closeTo(0.3, 0.01));
    expect(motion.stillFraction, lessThan(motionRejectStillFractionThreshold));
  });

  test('a window that is 10% motion is still mostly still', () {
    final motionEnd = start.add(const Duration(minutes: 48)); // 10% of 8h
    final motion = sensorMotionInWindow([
      SleepSegmentEvent(startUtc: start, endUtc: motionEnd, status: 2),
      SleepSegmentEvent(startUtc: motionEnd, endUtc: end, status: 1),
    ], start, end);

    expect(motion.hasCoverage, isTrue);
    expect(motion.hasMeaningfulMotion, isTrue);
    expect(motion.stillFraction, closeTo(0.9, 0.01));
    expect(motion.stillFraction, greaterThanOrEqualTo(motionRejectStillFractionThreshold));
  });

  test('low-confidence classify samples inside the window count as motion', () {
    final sample1 = start.add(const Duration(hours: 1));
    final sample2 = start.add(const Duration(hours: 1, minutes: 30));
    final motion = sensorMotionInWindow([
      SleepClassifyEvent(timestampUtc: sample1, confidence: 90, motion: 0, light: 0),
      SleepClassifyEvent(timestampUtc: sample2, confidence: 10, motion: 5, light: 5),
    ], start, end);

    expect(motion.hasCoverage, isTrue);
    expect(motion.hasMeaningfulMotion, isTrue);
  });

  test('events entirely outside the window are ignored', () {
    final motion = sensorMotionInWindow([
      SleepSegmentEvent(
        startUtc: start.subtract(const Duration(hours: 2)),
        endUtc: start.subtract(const Duration(hours: 1)),
        status: 2,
      ),
    ], start, end);

    expect(motion.hasCoverage, isFalse);
    expect(motion.hasMeaningfulMotion, isFalse);
  });
}
