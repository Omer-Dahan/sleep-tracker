import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/core/nap.dart';
import 'package:sheket/data/night_csv.dart';
import 'package:sheket/data/night_repository.dart';

void main() {
  final night = Night(
    id: 1,
    startUtc: DateTime(2026, 11, 14, 21),
    endUtc: DateTime(2026, 11, 15, 5),
    awakenings: 0,
    createdAt: DateTime(2026, 11, 14, 21),
  );

  final nap = Nap(
    id: 1,
    sleepDate: '2026-11-14',
    startUtc: DateTime(2026, 11, 14, 14),
    plannedMinutes: 30,
    ringUtc: DateTime(2026, 11, 14, 14, 30),
    endedUtc: DateTime(2026, 11, 14, 14, 30),
    status: NapStatus.completed,
    createdAt: DateTime(2026, 11, 14, 14),
  );

  test('a nap row is its own CSV block, with technical columns, never mixed into the nights rows', () {
    final nightsCsv = encodeNightsCsv([night]);
    final napsCsv = encodeNapsCsv([nap]);

    expect(nightsCsv, isNot(contains('nap_')));
    expect(nightsCsv, isNot(contains(nap.duration.inMinutes.toString())));
    expect(
      napsCsv,
      'תנומות\n'
      'nap_date,nap_start,nap_minutes,nap_status\n'
      '2026-11-14,14:00,30,completed\n',
    );
  });

  test('an empty naps list still produces the header block', () {
    expect(
      encodeNapsCsv(const []),
      'תנומות\nnap_date,nap_start,nap_minutes,nap_status\n',
    );
  });

  test('naps are ordered by start time regardless of input order', () {
    final later = nap.copyWith(id: 2);
    final earlier = Nap(
      id: 3,
      sleepDate: '2026-11-14',
      startUtc: DateTime(2026, 11, 14, 10),
      plannedMinutes: 20,
      ringUtc: DateTime(2026, 11, 14, 10, 20),
      endedUtc: DateTime(2026, 11, 14, 10, 20),
      status: NapStatus.completed,
      createdAt: DateTime(2026, 11, 14, 10),
    );
    final csv = encodeNapsCsv([later, earlier]);
    final rows = csv.split('\n');
    expect(rows[2], startsWith('2026-11-14,10:00'));
    expect(rows[3], startsWith('2026-11-14,14:00'));
  });
}
