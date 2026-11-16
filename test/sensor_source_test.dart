import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/data/night_repository.dart';

void main() {
  final start = DateTime.utc(2026, 1, 2, 23);
  final end = DateTime.utc(2026, 1, 3, 7);
  final night = Night(
    startUtc: start,
    endUtc: end,
    awakenings: 0,
    createdAt: start,
  );

  test('a segment covering the whole night supports it with full confidence', () {
    final corroboration = corroborateNight(night, [
      SleepSegmentEvent(startUtc: start, endUtc: end, status: 1),
    ]);
    expect(corroboration.supported, isTrue);
    expect(corroboration.conflict, isFalse);
    expect(corroboration.confidence, 1.0);
  });

  test('overlapping segments are merged before summing, not double-counted', () {
    final corroboration = corroborateNight(night, [
      SleepSegmentEvent(
        startUtc: start,
        endUtc: start.add(const Duration(hours: 5)),
        status: 1,
      ),
      SleepSegmentEvent(
        startUtc: start.add(const Duration(hours: 4)),
        endUtc: end,
        status: 1,
      ),
    ]);
    expect(corroboration.supported, isTrue);
    expect(corroboration.confidence, 1.0);
  });

  test('an unsuccessful or barely-overlapping segment conflicts with the night', () {
    final barelyOverlapping = corroborateNight(night, [
      SleepSegmentEvent(
        startUtc: start.subtract(const Duration(hours: 2)),
        endUtc: start.add(const Duration(minutes: 30)),
        status: 1,
      ),
    ]);
    expect(barelyOverlapping.supported, isFalse);
    expect(barelyOverlapping.conflict, isTrue);
    expect(barelyOverlapping.confidence, lessThan(0.5));

    final unsuccessful = corroborateNight(night, [
      SleepSegmentEvent(startUtc: start, endUtc: end, status: 0),
    ]);
    expect(unsuccessful.supported, isFalse);
    expect(unsuccessful.confidence, 0.0);
  });

  test('no overlapping sensor data means no data, not a conflict', () {
    final corroboration = corroborateNight(night, [
      SleepSegmentEvent(
        startUtc: start.subtract(const Duration(days: 2)),
        endUtc: end.subtract(const Duration(days: 2)),
        status: 1,
      ),
    ]);
    expect(corroboration.supported, isFalse);
    expect(corroboration.conflict, isFalse);
    expect(corroboration.confidence, 0.0);

    expect(corroborateNight(night, const []), same(NightCorroboration.noData));
  });

  test('FakeSensorSource filters events by timestamp and tracks permission', () async {
    final source = FakeSensorSource();
    expect(await source.hasPermission(), isFalse);
    expect(await source.register(), isTrue);
    expect(await source.hasPermission(), isTrue);

    source.addEvent(SleepSegmentEvent(startUtc: start, endUtc: end, status: 1));
    source.addEvent(
      SleepClassifyEvent(
        timestampUtc: start.subtract(const Duration(days: 10)),
        confidence: 80,
        motion: 1,
        light: 0,
      ),
    );

    final recent = await source.eventsSince(start.subtract(const Duration(days: 1)));
    expect(recent, hasLength(1));
    expect(recent.single, isA<SleepSegmentEvent>());
  });
}
