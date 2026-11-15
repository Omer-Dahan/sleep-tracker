import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/timeline_layout.dart';

DateTime _utc(int day, int hour, int minute) =>
    DateTime.utc(2026, 1, day, hour, minute);

void main() {
  group('screenOnBlocksFor', () {
    test('a single segment leaves two edge blocks, not one band', () {
      final blocks = screenOnBlocksFor(
        [NightSegment(startUtc: _utc(1, 23, 32), endUtc: _utc(2, 6, 0))],
        _utc(1, 20, 0),
        _utc(2, 8, 0),
      );

      expect(blocks, hasLength(2));
      expect(blocks[0].startUtc, _utc(1, 20, 0));
      expect(blocks[0].endUtc, _utc(1, 23, 32));
      expect(blocks[1].startUtc, _utc(2, 6, 0));
      expect(blocks[1].endUtc, _utc(2, 8, 0));
    });

    test('a split night with a 26 minute use in the middle gives 3 blocks', () {
      final blocks = screenOnBlocksFor(
        [
          NightSegment(startUtc: _utc(1, 23, 0), endUtc: _utc(2, 1, 0)),
          NightSegment(startUtc: _utc(2, 1, 26), endUtc: _utc(2, 6, 0)),
        ],
        _utc(1, 22, 0),
        _utc(2, 7, 0),
      );

      expect(blocks, hasLength(3));
      expect(blocks[0].startUtc, _utc(1, 22, 0));
      expect(blocks[0].endUtc, _utc(1, 23, 0));
      expect(blocks[1].startUtc, _utc(2, 1, 0));
      expect(blocks[1].endUtc, _utc(2, 1, 26));
      expect(blocks[1].endUtc.difference(blocks[1].startUtc).inMinutes, 26);
      expect(blocks[2].startUtc, _utc(2, 6, 0));
      expect(blocks[2].endUtc, _utc(2, 7, 0));
    });

    test('a night that starts at 00:10 leaves no leading block', () {
      final blocks = screenOnBlocksFor(
        [NightSegment(startUtc: _utc(2, 0, 10), endUtc: _utc(2, 6, 30))],
        _utc(2, 0, 10),
        _utc(2, 9, 0),
      );

      expect(blocks, hasLength(1));
      expect(blocks[0].startUtc, _utc(2, 6, 30));
      expect(blocks[0].endUtc, _utc(2, 9, 0));
    });

    test('a segment that fills the whole range leaves no blocks', () {
      final blocks = screenOnBlocksFor(
        [NightSegment(startUtc: _utc(1, 20, 0), endUtc: _utc(2, 8, 0))],
        _utc(1, 20, 0),
        _utc(2, 8, 0),
      );

      expect(blocks, isEmpty);
    });
  });

  group('fractionOfTime / timeAtFraction', () {
    test('round-trips a time within the range', () {
      final rangeStart = _utc(1, 20, 0);
      final rangeEnd = _utc(2, 8, 0);
      final time = _utc(1, 23, 0);

      final fraction = fractionOfTime(time, rangeStart, rangeEnd);
      expect(timeAtFraction(fraction, rangeStart, rangeEnd), time);
    });

    test('clamps to [0, 1] outside the range', () {
      final rangeStart = _utc(1, 20, 0);
      final rangeEnd = _utc(2, 8, 0);

      expect(fractionOfTime(_utc(1, 10, 0), rangeStart, rangeEnd), 0.0);
      expect(fractionOfTime(_utc(2, 20, 0), rangeStart, rangeEnd), 1.0);
    });
  });
}
