import '../core/nap.dart';
import 'night_repository.dart';

String encodeNightsCsv(List<Night> nights) {
  final breakCount = nights.fold(
    1,
    (count, night) => night.breaks.length > count ? night.breaks.length : count,
  );
  final buffer = StringBuffer('תאריך,שעת שכיבה,שעת יקיצה,משך בדקות,התעוררויות');
  for (var index = 1; index <= breakCount; index++) {
    final suffix = index == 1 ? '' : ' $index';
    buffer.write(',תחילת הפסקה$suffix,דקות הפסקה$suffix');
  }
  buffer.writeln();

  for (final night in nights) {
    final start = night.startUtc.toLocal();
    final date =
        '${start.year}-${_twoDigits(start.month)}-${_twoDigits(start.day)}';
    buffer.write(
      '$date,${_clockLabel(start)},${_clockLabel(night.endUtc)},'
      '${night.duration.inMinutes},${night.awakenings}',
    );
    for (final pause in night.breaks) {
      buffer.write(
        ',${_clockLabel(pause.startUtc)},${pause.duration.inMinutes}',
      );
    }
    for (var index = night.breaks.length; index < breakCount; index++) {
      buffer.write(',,');
    }
    buffer.writeln();
  }
  return buffer.toString();
}

/// Naps are never merged into [encodeNightsCsv]'s rows: they get their own
/// Hebrew-titled block with technical (snake_case) column names, so a
/// spreadsheet opened with both never mixes a nap's duration into a night's.
String encodeNapsCsv(List<Nap> naps) {
  final buffer = StringBuffer('תנומות\n');
  buffer.writeln('nap_date,nap_start,nap_minutes,nap_status');
  final ordered = [...naps]..sort((a, b) => a.startUtc.compareTo(b.startUtc));
  for (final nap in ordered) {
    final start = nap.startUtc.toLocal();
    final date =
        '${start.year}-${_twoDigits(start.month)}-${_twoDigits(start.day)}';
    buffer.writeln(
      '$date,${_clockLabel(start)},${nap.duration.inMinutes},${nap.status.name}',
    );
  }
  return buffer.toString();
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _clockLabel(DateTime time) {
  final local = time.toLocal();
  return '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}';
}
