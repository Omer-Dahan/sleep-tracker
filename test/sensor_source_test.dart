import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/data/night_repository.dart';

/// A [SensorSource] whose [register]/[hasPermission] never complete, so only
/// the [BoundedSensorSource] timeout can resolve a call to them.
class _NeverCompletingSensorSource extends FakeSensorSource {
  @override
  Future<SensorRegistrationOutcome> register() => Completer<SensorRegistrationOutcome>().future;

  @override
  Future<bool> hasPermission() => Completer<bool>().future;
}

void main() {
  final start = DateTime.utc(2026, 1, 2, 23);
  final end = DateTime.utc(2026, 1, 3, 7);
  final night = Night(
    startUtc: start,
    endUtc: end,
    awakenings: 0,
    createdAt: start,
  );

  test(
    'a segment covering the whole night plus confident classify events is supported',
    () {
      final corroboration = corroborateNight(night, [
        SleepSegmentEvent(startUtc: start, endUtc: end, status: 1),
        SleepClassifyEvent(
          timestampUtc: start.add(const Duration(hours: 2)),
          confidence: 90,
          motion: 0,
          light: 0,
        ),
        SleepClassifyEvent(
          timestampUtc: start.add(const Duration(hours: 4)),
          confidence: 70,
          motion: 0,
          light: 0,
        ),
      ]);
      expect(corroboration.supported, isTrue);
      expect(corroboration.conflict, isFalse);
      expect(corroboration.confidence, closeTo(0.8, 1e-9));
      expect(corroboration.overlapMinutes, night.duration.inMinutes);
    },
  );

  test('full overlap with low classify confidence is neither supported nor a conflict', () {
    final corroboration = corroborateNight(night, [
      SleepSegmentEvent(startUtc: start, endUtc: end, status: 1),
      SleepClassifyEvent(
        timestampUtc: start.add(const Duration(hours: 2)),
        confidence: 20,
        motion: 1,
        light: 1,
      ),
    ]);
    expect(corroboration.supported, isFalse);
    expect(corroboration.conflict, isFalse);
    expect(corroboration.confidence, closeTo(0.2, 1e-9));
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
      SleepClassifyEvent(
        timestampUtc: start.add(const Duration(hours: 2)),
        confidence: 100,
        motion: 0,
        light: 0,
      ),
    ]);
    expect(corroboration.overlapMinutes, night.duration.inMinutes);
    expect(corroboration.supported, isTrue);
  });

  test('a barely-overlapping or unsuccessful segment conflicts with the night', () {
    final barelyOverlapping = corroborateNight(night, [
      SleepSegmentEvent(
        startUtc: start.subtract(const Duration(hours: 2)),
        endUtc: start.add(const Duration(minutes: 30)),
        status: 1,
      ),
    ]);
    expect(barelyOverlapping.supported, isFalse);
    expect(barelyOverlapping.conflict, isTrue);

    // An unsuccessful-status segment carries no sleep/wake signal, so it
    // doesn't count towards overlap; paired with a classify event inside
    // the window, the lack of overlap still conflicts.
    final unsuccessful = corroborateNight(night, [
      SleepSegmentEvent(startUtc: start, endUtc: end, status: 0),
      SleepClassifyEvent(
        timestampUtc: start.add(const Duration(hours: 1)),
        confidence: 90,
        motion: 0,
        light: 0,
      ),
    ]);
    expect(unsuccessful.supported, isFalse);
    expect(unsuccessful.conflict, isTrue);
    expect(unsuccessful.overlapMinutes, 0);
  });

  test('classify events alone, with no overlapping segment, conflict too', () {
    final corroboration = corroborateNight(night, [
      SleepClassifyEvent(
        timestampUtc: start.add(const Duration(hours: 1)),
        confidence: 90,
        motion: 0,
        light: 0,
      ),
    ]);
    expect(corroboration.conflict, isTrue);
    expect(corroboration.supported, isFalse);
  });

  test('no overlapping sensor data at all means no data, not a conflict', () {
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
    expect(corroboration.overlapMinutes, 0);

    expect(corroborateNight(night, const []), same(NightCorroboration.noData));
  });

  test('FakeSensorSource filters events by timestamp and tracks permission', () async {
    final source = FakeSensorSource();
    expect(await source.hasPermission(), isFalse);
    expect((await source.register()).code, SensorRegistrationCode.success);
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

  test('registerBounded times out to unavailable instead of hanging forever', () {
    FakeAsync().run((async) {
      final source = _NeverCompletingSensorSource();
      SensorRegistrationOutcome? result;
      unawaited(source.registerBounded().then((value) => result = value));

      async.elapse(sensorSourceCallTimeout);

      expect(result, isNotNull);
      expect(result!.code, SensorRegistrationCode.unavailable);
    });
  });

  test('hasPermissionBounded times out to false instead of hanging forever', () {
    FakeAsync().run((async) {
      final source = _NeverCompletingSensorSource();
      bool? result;
      unawaited(source.hasPermissionBounded().then((value) => result = value));

      async.elapse(sensorSourceCallTimeout);

      expect(result, isFalse);
    });
  });
}
