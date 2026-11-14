import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/night_repository.dart';
import '../theme/tokens.dart';

/// Tracks recent start/end corrections in shared_preferences and, once three
/// similar corrections (same direction, within 15 minutes of each other)
/// land for the same handle, folds them into a persisted offset.
class CorrectionTracker {
  CorrectionTracker(this._prefs);

  final SharedPreferences _prefs;

  static const maxHistory = 3;
  static const similarWindow = Duration(minutes: 15);

  String _historyKey(String handle) => 'correction_history_$handle';
  String _offsetKey(String handle) => 'offset_${handle}_minutes';

  Duration currentOffset(String handle) {
    return Duration(minutes: _prefs.getInt(_offsetKey(handle)) ?? 0);
  }

  /// Records a correction of [delta] for [handle] ('start' or 'end'). If
  /// this completes a run of [maxHistory] corrections that all point the
  /// same direction and stay within [similarWindow] of each other, their
  /// average is folded into a stored offset, which is returned so the
  /// caller can apply it immediately; otherwise returns [Duration.zero].
  Future<Duration> recordCorrection(String handle, Duration delta) async {
    if (delta == Duration.zero) return Duration.zero;

    final historyKey = _historyKey(handle);
    final history = _prefs.getStringList(historyKey) ?? <String>[];
    final updated = [...history, delta.inMinutes.toString()];
    final trimmed =
        updated.length > maxHistory ? updated.sublist(updated.length - maxHistory) : updated;
    await _prefs.setStringList(historyKey, trimmed);

    if (trimmed.length < maxHistory) return Duration.zero;

    final values = trimmed.map(int.parse).toList();
    final sameDirection = values.first != 0 && values.every((v) => v.sign == values.first.sign);
    final spreadMinutes = values.reduce(math.max) - values.reduce(math.min);
    if (!sameDirection || spreadMinutes > similarWindow.inMinutes) return Duration.zero;

    final averageMinutes = (values.reduce((a, b) => a + b) / values.length).round();
    final newOffset = currentOffset(handle) + Duration(minutes: averageMinutes);
    await _prefs.setInt(_offsetKey(handle), newOffset.inMinutes);
    await _prefs.remove(historyKey);
    return Duration(minutes: averageMinutes);
  }
}

class NightScreen extends StatefulWidget {
  const NightScreen({super.key, required this.night, required this.repository});

  final Night night;
  final NightRepository repository;

  @override
  State<NightScreen> createState() => _NightScreenState();
}

class _NightScreenState extends State<NightScreen> {
  late DateTime _start;
  late DateTime _end;
  late final DateTime _originalStart;
  late final DateTime _originalEnd;
  late DateTime _rangeStart;
  late DateTime _rangeEnd;

  List<NightSegment> _segments = const [];
  bool _loading = true;
  bool _saving = false;
  String? _savedMessage;

  static const _minSelection = Duration(minutes: 30);
  static const _rangePadding = Duration(hours: 3);

  @override
  void initState() {
    super.initState();
    _start = widget.night.startUtc;
    _end = widget.night.endUtc;
    _originalStart = widget.night.startUtc;
    _originalEnd = widget.night.endUtc;
    _rangeStart = _start.subtract(_rangePadding);
    _rangeEnd = _end.add(_rangePadding);
    _load();
  }

  Future<void> _load() async {
    final id = widget.night.id;
    final segments = id == null ? const <NightSegment>[] : await widget.repository.segmentsForNight(id);
    if (mounted) {
      setState(() {
        _segments = segments;
        _loading = false;
      });
    }
  }

  Duration get _rangeTotal => _rangeEnd.difference(_rangeStart);

  double _fractionOf(DateTime time) {
    final total = _rangeTotal.inMilliseconds;
    if (total == 0) return 0;
    final offset = time.difference(_rangeStart).inMilliseconds;
    return (offset / total).clamp(0.0, 1.0);
  }

  DateTime _timeAtFraction(double fraction) {
    final clamped = fraction.clamp(0.0, 1.0);
    return _rangeStart.add(Duration(milliseconds: (_rangeTotal.inMilliseconds * clamped).round()));
  }

  void _dragStart(double deltaFraction) {
    setState(() {
      final candidate = _timeAtFraction(_fractionOf(_start) + deltaFraction);
      final latest = _end.subtract(_minSelection);
      _start = candidate.isAfter(latest) ? latest : (candidate.isBefore(_rangeStart) ? _rangeStart : candidate);
    });
  }

  void _dragEnd(double deltaFraction) {
    setState(() {
      final candidate = _timeAtFraction(_fractionOf(_end) + deltaFraction);
      final earliest = _start.add(_minSelection);
      _end = candidate.isBefore(earliest) ? earliest : (candidate.isAfter(_rangeEnd) ? _rangeEnd : candidate);
    });
  }

  void _markNotAsleep(NightSegment onBlock) {
    setState(() {
      final midpoint = onBlock.startUtc.add(onBlock.endUtc.difference(onBlock.startUtc) ~/ 2);
      final distanceToStart = midpoint.difference(_start).abs();
      final distanceToEnd = midpoint.difference(_end).abs();
      if (distanceToStart <= distanceToEnd) {
        final candidate = onBlock.endUtc;
        _start = candidate.isAfter(_end.subtract(_minSelection)) ? _end.subtract(_minSelection) : candidate;
      } else {
        final candidate = onBlock.startUtc;
        _end = candidate.isBefore(_start.add(_minSelection)) ? _start.add(_minSelection) : candidate;
      }
    });
  }

  List<NightSegment> get _screenOnBlocks {
    final sorted = [..._segments]..sort((a, b) => a.startUtc.compareTo(b.startUtc));
    final blocks = <NightSegment>[];
    var cursor = _rangeStart;
    for (final segment in sorted) {
      if (segment.startUtc.isAfter(cursor)) {
        blocks.add(NightSegment(startUtc: cursor, endUtc: segment.startUtc));
      }
      if (segment.endUtc.isAfter(cursor)) cursor = segment.endUtc;
    }
    if (_rangeEnd.isAfter(cursor)) {
      blocks.add(NightSegment(startUtc: cursor, endUtc: _rangeEnd));
    }
    return blocks;
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _savedMessage = null;
    });

    final prefs = await SharedPreferences.getInstance();
    final tracker = CorrectionTracker(prefs);

    var finalStart = _start;
    var finalEnd = _end;

    final startDelta = _start.difference(_originalStart);
    final shiftFromStart = await tracker.recordCorrection('start', startDelta);
    if (shiftFromStart != Duration.zero) finalStart = finalStart.add(shiftFromStart);

    final endDelta = _end.difference(_originalEnd);
    final shiftFromEnd = await tracker.recordCorrection('end', endDelta);
    if (shiftFromEnd != Duration.zero) finalEnd = finalEnd.add(shiftFromEnd);

    final corrected = startDelta != Duration.zero || endDelta != Duration.zero;

    await widget.repository.upsertNight(
      start: finalStart,
      end: finalEnd,
      awakenings: widget.night.awakenings,
      segments: _segments,
      corrected: corrected,
    );

    if (!mounted) return;
    setState(() {
      _start = finalStart;
      _end = finalEnd;
      _saving = false;
      _savedMessage = 'התיקון נשמר';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_nightHeaderLabel(widget.night.startUtc))),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${_formatTime(_start)} עד ${_formatTime(_end)}',
                      style: Theme.of(context).textTheme.titleLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: AppSpacing.xl),
                    _Timeline(
                      rangeStart: _rangeStart,
                      rangeEnd: _rangeEnd,
                      start: _start,
                      end: _end,
                      screenOnBlocks: _screenOnBlocks,
                      fractionOf: _fractionOf,
                      onDragStart: _dragStart,
                      onDragEnd: _dragEnd,
                      onTapScreenOnBlock: _markNotAsleep,
                    ),
                    const SizedBox(height: AppSpacing.xl),
                    OutlinedButton.icon(
                      onPressed: _saving ? null : () => _markNotAsleep(NightSegment(startUtc: _start, endUtc: _end)),
                      icon: const Icon(Icons.bedtime_outlined),
                      label: const Text('לא ישנתי אז'),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('שמירת תיקון'),
                    ),
                    if (_savedMessage != null) ...[
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        _savedMessage!,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ],
                  ],
                ),
              ),
      ),
    );
  }
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _formatTime(DateTime utc) {
  final local = utc.toLocal();
  return '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}';
}

/// Hebrew weekday names, indexed by [DateTime.weekday] (1 = Monday .. 7 = Sunday).
const _hebrewWeekdayNames = ['שני', 'שלישי', 'רביעי', 'חמישי', 'שישי', 'שבת', 'ראשון'];

const _hebrewMonthNames = [
  'ינואר', 'פברואר', 'מרץ', 'אפריל', 'מאי', 'יוני', 'יולי', 'אוגוסט', 'ספטמבר', 'אוקטובר', 'נובמבר', 'דצמבר',
];

/// e.g. "ליל שבת, 14 בנובמבר" for a night starting Friday evening — the
/// Jewish day name is that of the day the night leads into, not the day it starts.
String _nightHeaderLabel(DateTime utc) {
  final local = utc.toLocal();
  final nextDayName = _hebrewWeekdayNames[local.weekday % 7];
  final monthName = _hebrewMonthNames[local.month - 1];
  return 'ליל $nextDayName, ${local.day} ב$monthName';
}

class _Timeline extends StatelessWidget {
  const _Timeline({
    required this.rangeStart,
    required this.rangeEnd,
    required this.start,
    required this.end,
    required this.screenOnBlocks,
    required this.fractionOf,
    required this.onDragStart,
    required this.onDragEnd,
    required this.onTapScreenOnBlock,
  });

  final DateTime rangeStart;
  final DateTime rangeEnd;
  final DateTime start;
  final DateTime end;
  final List<NightSegment> screenOnBlocks;
  final double Function(DateTime) fractionOf;
  final void Function(double deltaFraction) onDragStart;
  final void Function(double deltaFraction) onDragEnd;
  final void Function(NightSegment block) onTapScreenOnBlock;

  static const _trackHeight = 56.0;
  static const _handleWidth = 20.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final startX = fractionOf(start) * width;
        final endX = fractionOf(end) * width;

        return SizedBox(
          height: _trackHeight + AppSpacing.xl,
          child: Stack(
            children: [
              Positioned(
                top: AppSpacing.md,
                left: 0,
                right: 0,
                height: _trackHeight,
                child: CustomPaint(
                  painter: _TimelinePainter(
                    screenOnFractions: screenOnBlocks
                        .map((b) => (fractionOf(b.startUtc), fractionOf(b.endUtc)))
                        .toList(),
                    selectionStartFraction: fractionOf(start),
                    selectionEndFraction: fractionOf(end),
                  ),
                ),
              ),
              for (final block in screenOnBlocks)
                Positioned(
                  top: AppSpacing.md,
                  height: _trackHeight,
                  left: fractionOf(block.startUtc) * width,
                  width: math.max(1.0, (fractionOf(block.endUtc) - fractionOf(block.startUtc)) * width),
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => onTapScreenOnBlock(block),
                  ),
                ),
              Positioned(
                top: 0,
                left: (startX - _handleWidth / 2).clamp(0.0, width - _handleWidth),
                child: _Handle(
                  onDrag: (dx) => onDragStart(dx / width),
                ),
              ),
              Positioned(
                top: 0,
                left: (endX - _handleWidth / 2).clamp(0.0, width - _handleWidth),
                child: _Handle(
                  onDrag: (dx) => onDragEnd(dx / width),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Handle extends StatelessWidget {
  const _Handle({required this.onDrag});

  final void Function(double dx) onDrag;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).brightness == Brightness.dark
        ? AppColorsDark.terracotta
        : AppColorsLight.terracotta;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: (details) => onDrag(details.delta.dx),
      child: Container(
        width: 20,
        height: 56 + AppSpacing.xl,
        alignment: Alignment.center,
        child: Container(
          width: 6,
          height: 56 + AppSpacing.xl - AppSpacing.md,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      ),
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.screenOnFractions,
    required this.selectionStartFraction,
    required this.selectionEndFraction,
  });

  final List<(double, double)> screenOnFractions;
  final double selectionStartFraction;
  final double selectionEndFraction;

  @override
  void paint(Canvas canvas, Size size) {
    final trackRect = Rect.fromLTWH(0, 0, size.width, size.height);
    final trackRRect = RRect.fromRectAndRadius(trackRect, const Radius.circular(AppRadii.card));

    final background = Paint()..color = AppColorsLight.cardBorder.withValues(alpha: 0.5);
    canvas.drawRRect(trackRRect, background);

    final selectionPaint = Paint()..color = AppColorsLight.pine.withValues(alpha: 0.35);
    final selectionRect = Rect.fromLTWH(
      selectionStartFraction * size.width,
      0,
      (selectionEndFraction - selectionStartFraction) * size.width,
      size.height,
    );
    canvas.drawRect(selectionRect, selectionPaint);

    final screenOnPaint = Paint()..color = AppColorsLight.terracotta;
    for (final (startFraction, endFraction) in screenOnFractions) {
      final rect = Rect.fromLTWH(
        startFraction * size.width,
        size.height * 0.3,
        math.max(2.0, (endFraction - startFraction) * size.width),
        size.height * 0.4,
      );
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(4)), screenOnPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _TimelinePainter oldDelegate) {
    return oldDelegate.screenOnFractions != screenOnFractions ||
        oldDelegate.selectionStartFraction != selectionStartFraction ||
        oldDelegate.selectionEndFraction != selectionEndFraction;
  }
}
