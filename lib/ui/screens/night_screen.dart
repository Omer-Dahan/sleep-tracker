import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/error_log.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/motion.dart';
import '../theme/tokens.dart';
import '../widgets/time_wheel_sheet.dart';
import 'timeline_layout.dart';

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
  /// average is folded into a stored offset, which is returned for future
  /// predictions; otherwise returns [Duration.zero].
  Future<Duration> recordCorrection(String handle, Duration delta) async {
    if (delta == Duration.zero) return Duration.zero;

    final historyKey = _historyKey(handle);
    final history = _prefs.getStringList(historyKey) ?? <String>[];
    final updated = [...history, delta.inMinutes.toString()];
    final trimmed = updated.length > maxHistory
        ? updated.sublist(updated.length - maxHistory)
        : updated;
    await _prefs.setStringList(historyKey, trimmed);

    if (trimmed.length < maxHistory) return Duration.zero;

    final values = trimmed.map(int.parse).toList();
    final sameDirection =
        values.first != 0 && values.every((v) => v.sign == values.first.sign);
    final spreadMinutes = values.reduce(math.max) - values.reduce(math.min);
    if (!sameDirection || spreadMinutes > similarWindow.inMinutes) {
      return Duration.zero;
    }

    final averageMinutes = (values.reduce((a, b) => a + b) / values.length)
        .round();
    final newOffset = currentOffset(handle) + Duration(minutes: averageMinutes);
    await _prefs.setInt(_offsetKey(handle), newOffset.inMinutes);
    await _prefs.remove(historyKey);
    return Duration(minutes: averageMinutes);
  }
}

class NightScreen extends StatefulWidget {
  const NightScreen({
    super.key,
    required this.night,
    required this.repository,
    this.heroTag,
  });

  final Night night;
  final NightRepository repository;

  /// When set, wraps the timeline in a [Hero] with this tag so a push from
  /// a matching source (the Today screen's week bar) flies the bar
  /// rectangle into the timeline band instead of a plain fade/slide.
  final Object? heroTag;

  @override
  State<NightScreen> createState() => _NightScreenState();
}

enum _SaveFailure { missingNight, database, unexpected, excludesBreak }

class _NightScreenState extends State<NightScreen> {
  late DateTime _start;
  late DateTime _end;
  late DateTime _savedStart;
  late DateTime _savedEnd;
  late DateTime _rangeStart;
  late DateTime _rangeEnd;

  late Night _night;
  bool _editingBreak = false;
  bool _changingBreak = false;
  TimeOfDay? _breakStart;
  TimeOfDay? _breakEnd;
  String? _breakError;

  List<NightSegment> _segments = const [];
  bool _loading = true;
  bool _saving = false;
  bool _draggingStart = false;
  bool _draggingEnd = false;
  String? _savedMessage;
  _SaveFailure? _saveFailure;

  static const _defaultMinSelection = Duration(minutes: 30);

  Duration get _minSelection {
    final recorded = widget.night.endUtc.difference(widget.night.startUtc);
    return recorded > Duration.zero && recorded < _defaultMinSelection
        ? recorded
        : _defaultMinSelection;
  }

  static const _rangePadding = Duration(hours: 3);

  @override
  void initState() {
    super.initState();
    _night = widget.night;
    _start = _night.startUtc;
    _end = widget.night.endUtc;
    _savedStart = widget.night.startUtc;
    _savedEnd = widget.night.endUtc;
    _rangeStart = _start.subtract(_rangePadding);
    _rangeEnd = _end.add(_rangePadding);
    _load();
  }

  Future<void> _load() async {
    final id = widget.night.id;
    final segments = id == null
        ? const <NightSegment>[]
        : await widget.repository.segmentsForNight(id);
    if (mounted) {
      setState(() {
        _segments = segments;
        _loading = false;
      });
    }
  }

  bool get _isEmptySelection => !_start.isBefore(_end);

  double _fractionOf(DateTime time) =>
      fractionOfTime(time, _rangeStart, _rangeEnd);

  DateTime _timeAtFraction(double fraction) =>
      timeAtFraction(fraction, _rangeStart, _rangeEnd);

  void _dragStart(double deltaFraction) {
    if (_saving) return;
    setState(() {
      final candidate = _timeAtFraction(_fractionOf(_start) + deltaFraction);
      final latest = _end.subtract(_minSelection);
      _start = candidate.isAfter(latest)
          ? latest
          : (candidate.isBefore(_rangeStart) ? _rangeStart : candidate);
    });
  }

  void _dragEnd(double deltaFraction) {
    if (_saving) return;
    setState(() {
      final candidate = _timeAtFraction(_fractionOf(_end) + deltaFraction);
      final earliest = _start.add(_minSelection);
      _end = candidate.isBefore(earliest)
          ? earliest
          : (candidate.isAfter(_rangeEnd) ? _rangeEnd : candidate);
    });
  }

  void _markNotAsleep(NightSegment onBlock) {
    setState(() {
      final midpoint = onBlock.startUtc.add(
        onBlock.endUtc.difference(onBlock.startUtc) ~/ 2,
      );
      final distanceToStart = midpoint.difference(_start).abs();
      final distanceToEnd = midpoint.difference(_end).abs();
      if (distanceToStart <= distanceToEnd) {
        final candidate = onBlock.endUtc;
        _start = candidate.isAfter(_end.subtract(_minSelection))
            ? _end.subtract(_minSelection)
            : candidate;
      } else {
        final candidate = onBlock.startUtc;
        _end = candidate.isBefore(_start.add(_minSelection))
            ? _start.add(_minSelection)
            : candidate;
      }
    });
  }

  /// Midpoints of the recorded gaps between consecutive sleep segments,
  /// clipped to the selection, used to mark awakenings on the timeline.
  /// Derived from [_night.detectedAwakenings] itself (both the count and the
  /// candidate gaps come from the same stored segments) so the marks and
  /// the detected count agree. Manually entered breaks have their own gaps.
  List<DateTime> get _awakeningMarks {
    if (_night.detectedAwakenings == 0) return const [];
    final sorted = [..._segments]
      ..sort((a, b) => a.startUtc.compareTo(b.startUtc));
    final marks = <DateTime>[];
    for (var i = 0; i < sorted.length - 1; i++) {
      final gapStart = sorted[i].endUtc;
      final gapEnd = sorted[i + 1].startUtc;
      final overlapStart = gapStart.isAfter(_start) ? gapStart : _start;
      final overlapEnd = gapEnd.isBefore(_end) ? gapEnd : _end;
      if (overlapStart.isBefore(overlapEnd)) {
        marks.add(overlapStart.add(overlapEnd.difference(overlapStart) ~/ 2));
      }
    }
    return marks.take(_night.detectedAwakenings).toList();
  }

  List<NightSegment> get _screenOnBlocks =>
      screenOnBlocksFor(_segments, _rangeStart, _rangeEnd);

  Future<void> _save() async {
    final finalStart = _start;
    final finalEnd = _end;
    if (_saving || (finalStart == _savedStart && finalEnd == _savedEnd)) {
      return;
    }

    setState(() {
      _saving = true;
      _savedMessage = null;
      _saveFailure = null;
    });

    final startDelta = finalStart.difference(_savedStart);
    final endDelta = finalEnd.difference(_savedEnd);
    final id = widget.night.id;
    if (id == null) {
      _showSaveFailure(_SaveFailure.missingNight);
      return;
    }

    try {
      _night = await widget.repository.upsertNight(
        nightId: id,
        start: finalStart,
        end: finalEnd,
        awakenings: _night.detectedAwakenings,
        segments: _segments,
        corrected: true,
      );
    } catch (error) {
      ErrorLog.instance.trace('night.correction.save', error.toString());
      _showSaveFailure(switch (error) {
        ArgumentError() => _SaveFailure.excludesBreak,
        StateError() => _SaveFailure.missingNight,
        DatabaseException() => _SaveFailure.database,
        _ => _SaveFailure.unexpected,
      });
      return;
    }

    ErrorLog.instance.trace(
      'night.correction.saved',
      'id=$id previous_start=${_savedStart.toLocal().toIso8601String()} '
          'start=${finalStart.toLocal().toIso8601String()} end=${finalEnd.toLocal().toIso8601String()}',
    );

    try {
      final tracker = CorrectionTracker(await SharedPreferences.getInstance());
      await tracker.recordCorrection('start', startDelta);
      await tracker.recordCorrection('end', endDelta);
    } catch (error) {
      ErrorLog.instance.trace('night.correction.track', error.toString());
    }

    if (!mounted) return;
    setState(() {
      _savedStart = finalStart;
      _savedEnd = finalEnd;
      _saving = false;
      _savedMessage = 'התיקון נשמר';
    });
  }

  void _showSaveFailure(_SaveFailure failure) {
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (failure == _SaveFailure.excludesBreak) {
        _start = _savedStart;
        _end = _savedEnd;
      }
      _saveFailure = failure;
    });
  }

  Future<void> _pickBreakTime({required bool start}) async {
    final initial = start ? _breakStart : _breakEnd;
    final midpoint = _savedStart.add(_savedEnd.difference(_savedStart) ~/ 2);
    final picked = await showTimeWheelSheet(
      context,
      initial: initial ?? TimeOfDay.fromDateTime(midpoint.toLocal()),
      title: start ? 'תחילת ההפסקה' : 'סיום ההפסקה',
      exactMinutes: true,
    );
    if (!mounted || picked == null) return;
    setState(() {
      if (start) {
        _breakStart = picked;
      } else {
        _breakEnd = picked;
      }
      _breakError = null;
    });
  }

  DateTime? _timeWithinNight(TimeOfDay time, DateTime earliest) {
    final start = earliest.toLocal();
    final end = _savedEnd.toLocal();
    var day = DateTime(start.year, start.month, start.day);
    while (!day.isAfter(end)) {
      final candidate = DateTime(
        day.year,
        day.month,
        day.day,
        time.hour,
        time.minute,
      );
      if (candidate.hour == time.hour &&
          candidate.minute == time.minute &&
          !candidate.isBefore(earliest) &&
          !candidate.isAfter(end)) {
        return candidate.toUtc();
      }
      day = DateTime(day.year, day.month, day.day + 1);
    }
    return null;
  }

  void _confirmBreak() {
    final start = _timeWithinNight(_breakStart!, _savedStart);
    final end = start == null
        ? null
        : _timeWithinNight(
            _breakEnd!,
            start.add(const Duration(milliseconds: 1)),
          );
    if (start == null || end == null) {
      setState(
        () => _breakError =
            'בחר שעות בתוך הלילה, כך שסיום ההפסקה יהיה אחרי תחילתה.',
      );
      return;
    }
    final pause = NightBreak(startUtc: start, endUtc: end);
    if (_night.breaks.any(pause.overlaps)) {
      setState(() => _breakError = 'הזמן שבחרת חופף להפסקה שכבר רשמת.');
      return;
    }
    _changeBreak(pause);
  }

  Future<void> _changeBreak(NightBreak pause, {bool remove = false}) async {
    setState(() {
      _changingBreak = true;
      _breakError = null;
    });
    try {
      final id = _night.id!;
      final night = remove
          ? await widget.repository.removeBreak(id, pause)
          : await widget.repository.addBreak(id, pause);
      if (!mounted) return;
      setState(() {
        _night = night;
        if (!remove) {
          _editingBreak = false;
          _breakStart = null;
          _breakEnd = null;
        }
      });
    } on ArgumentError {
      if (mounted) {
        setState(
          () => _breakError = 'בחר הפסקה בתוך הלילה שאינה חופפת להפסקה אחרת.',
        );
      }
    } catch (error) {
      ErrorLog.instance.trace('night.break.save', error.toString());
      if (mounted) {
        setState(() => _breakError = 'לא הצלחנו לעדכן את ההפסקה. נסה שוב.');
      }
    } finally {
      if (mounted) setState(() => _changingBreak = false);
    }
  }

  Widget _breakTimeButton({required bool start}) {
    final time = start ? _breakStart : _breakEnd;
    final label = start ? 'תחילת ההפסקה' : 'סיום ההפסקה';
    return TextButton(
      onPressed: _changingBreak ? null : () => _pickBreakTime(start: start),
      child: Text(
        time == null
            ? label
            : '$label ${_twoDigits(time.hour)}:${_twoDigits(time.minute)}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cardBorder = Theme.of(context).brightness == Brightness.dark
        ? AppColorsDark.cardBorder
        : AppColorsLight.cardBorder;
    final muted = Theme.of(context).colorScheme.onSurface
        .withValues(alpha: 0.6);
    final unchanged = _start == _savedStart && _end == _savedEnd;
    final breaks = _night.breaks
        .where((pause) => pause.fits(_start, _end))
        .toList();
    final breakDuration = breaks.fold(
      Duration.zero,
      (total, pause) => total + pause.duration,
    );
    final duration = _end.difference(_start) - breakDuration;
    final status = switch (_saveFailure) {
      _SaveFailure.excludesBreak => 'טווח השינה צריך לכלול את הפסקות הערות.',
      _SaveFailure.missingNight => AppStrings.nightSaveMissing,
      _SaveFailure.database => AppStrings.nightSaveDatabase,
      _SaveFailure.unexpected => AppStrings.nightSaveUnexpected,
      null => _savedMessage,
    };

    return Scaffold(
      appBar: AppBar(title: Text(_nightHeaderLabel(widget.night.startUtc))),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : LayoutBuilder(
                builder: (context, constraints) {
                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(AppSpacing.xl),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: constraints.maxHeight - AppSpacing.xl * 2,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.start,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '${_formatTime(_start)} עד ${_formatTime(_end)}',
                            style: Theme.of(context).textTheme.titleLarge,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: AppSpacing.xl),
                          Text(
                            '${_formatHoursMinutes(duration)} · ${_awakeningsLabel(_night.detectedAwakenings + breaks.length)}',
                            style: Theme.of(context).textTheme.bodyLarge
                                ?.copyWith(color: muted),
                            textAlign: TextAlign.center,
                          ),
                          if (breakDuration > Duration.zero)
                            Text(
                              '${_formatHoursMinutes(breakDuration)} ערות בהפסקות',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          const SizedBox(height: AppSpacing.xl),
                          Container(
                            padding: const EdgeInsets.all(AppSpacing.lg),
                            decoration: BoxDecoration(
                              border: Border.all(color: cardBorder, width: 1),
                              borderRadius: BorderRadius.circular(
                                AppRadii.card,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _maybeHero(
                                  widget.heroTag,
                                  IgnorePointer(
                                    ignoring:
                                        _saving ||
                                        _changingBreak ||
                                        _editingBreak,
                                    child: AnimatedSwitcher(
                                      duration: reduceMotion(context)
                                          ? Duration.zero
                                          : const Duration(milliseconds: 240),
                                      switchInCurve: AppCurves.standard,
                                      switchOutCurve: AppCurves.standard,
                                      child: _isEmptySelection
                                          ? const _EmptyTimelineState(
                                              key: ValueKey('timeline-empty'),
                                            )
                                          : _Timeline(
                                              key: const ValueKey(
                                                'timeline-active',
                                              ),
                                              rangeStart: _rangeStart,
                                              rangeEnd: _rangeEnd,
                                              start: _start,
                                              end: _end,
                                              screenOnBlocks: _screenOnBlocks,
                                              awakeningMarks: _awakeningMarks,
                                              breaks: breaks,
                                              draggingStart: _draggingStart,
                                              draggingEnd: _draggingEnd,
                                              fractionOf: _fractionOf,
                                              onDragStart: _dragStart,
                                              onDragEnd: _dragEnd,
                                              onDragStartBegin: () => setState(
                                                () => _draggingStart = true,
                                              ),
                                              onDragStartEnd: (completed) {
                                                setState(
                                                  () => _draggingStart = false,
                                                );
                                                if (completed) _save();
                                              },
                                              onDragEndBegin: () => setState(
                                                () => _draggingEnd = true,
                                              ),
                                              onDragEndEnd: (completed) {
                                                setState(
                                                  () => _draggingEnd = false,
                                                );
                                                if (completed) _save();
                                              },
                                              onTapScreenOnBlock:
                                                  _markNotAsleep,
                                            ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: AppSpacing.sm),
                                _HourTicks(
                                  rangeStart: _rangeStart,
                                  rangeEnd: _rangeEnd,
                                  fractionOf: _fractionOf,
                                ),
                                for (final pause in _night.breaks)
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '${_formatTime(pause.startUtc)} עד ${_formatTime(pause.endUtc)}',
                                        ),
                                      ),
                                      TextButton(
                                        onPressed:
                                            _saving ||
                                                _changingBreak ||
                                                _editingBreak
                                            ? null
                                            : () => _changeBreak(
                                                pause,
                                                remove: true,
                                              ),
                                        child: const Text('הסרת הפסקה'),
                                      ),
                                    ],
                                  ),
                                const SizedBox(height: AppSpacing.lg),
                                if (!_isEmptySelection) ...[
                                  Text(
                                    AppStrings.todayDragHint,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                  const SizedBox(height: AppSpacing.md),
                                ],
                                const _Legend(),
                                if (_night.id != null && !_isEmptySelection)
                                  TextButton(
                                    onPressed:
                                        _saving ||
                                            _changingBreak ||
                                            _editingBreak ||
                                            !unchanged
                                        ? null
                                        : () => setState(() {
                                            _editingBreak = true;
                                            _breakError = null;
                                          }),
                                    child: const Text('הוספת הפסקת ערות'),
                                  ),
                                if (_editingBreak) ...[
                                  _breakTimeButton(start: true),
                                  _breakTimeButton(start: false),
                                  Wrap(
                                    alignment: WrapAlignment.center,
                                    spacing: AppSpacing.md,
                                    children: [
                                      TextButton(
                                        onPressed: _changingBreak
                                            ? null
                                            : () => setState(() {
                                                _editingBreak = false;
                                                _breakStart = null;
                                                _breakEnd = null;
                                                _breakError = null;
                                              }),
                                        child: const Text('ביטול'),
                                      ),
                                      FilledButton(
                                        onPressed:
                                            _changingBreak ||
                                                _breakStart == null ||
                                                _breakEnd == null
                                            ? null
                                            : _confirmBreak,
                                        child: const Text('שמירת הפסקה'),
                                      ),
                                    ],
                                  ),
                                ],
                                if (_breakError case final error?)
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      error,
                                      style: TextStyle(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .error,
                                      ),
                                    ),
                                  ),
                                const SizedBox(height: AppSpacing.lg),
                                Divider(color: cardBorder, height: 1),
                                const SizedBox(height: AppSpacing.lg),
                                OutlinedButton(
                                  onPressed:
                                      _saving || _changingBreak || _editingBreak
                                      ? null
                                      : () => _markNotAsleep(
                                          NightSegment(
                                            startUtc: _start,
                                            endUtc: _end,
                                          ),
                                        ),
                                  child: const Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.bedtime_outlined, size: 18),
                                      SizedBox(width: AppSpacing.sm),
                                      Text('לא ישנתי אז'),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: AppSpacing.md),
                                AnimatedOpacity(
                                  duration: reduceMotion(context)
                                      ? Duration.zero
                                      : AppDurations.base,
                                  curve: AppCurves.standard,
                                  opacity:
                                      (_saving ||
                                          _changingBreak ||
                                          _editingBreak ||
                                          unchanged)
                                      ? 0.5
                                      : 1.0,
                                  child: FilledButton(
                                    onPressed:
                                        (_saving ||
                                            _changingBreak ||
                                            _editingBreak ||
                                            unchanged)
                                        ? null
                                        : _save,
                                    child: AnimatedSwitcher(
                                      duration: reduceMotion(context)
                                          ? Duration.zero
                                          : AppDurations.base,
                                      switchInCurve: AppCurves.standard,
                                      switchOutCurve: AppCurves.standard,
                                      child: _saving
                                          ? const SizedBox(
                                              key: ValueKey('saving'),
                                              height: 18,
                                              width: 18,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Row(
                                              key: ValueKey('save-label'),
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.check_circle_outline,
                                                  size: 18,
                                                ),
                                                SizedBox(width: AppSpacing.sm),
                                                Text('שמירת תיקון'),
                                              ],
                                            ),
                                    ),
                                  ),
                                ),
                                if (status != null) ...[
                                  const SizedBox(height: AppSpacing.md),
                                  Text(
                                    status,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: _saveFailure == null
                                              ? null
                                              : Theme.of(context)
                                                    .colorScheme
                                                    .error,
                                        ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

/// Wraps [child] in a [Hero] under [tag] when [tag] is non-null, otherwise
/// returns [child] unwrapped.
Widget _maybeHero(Object? tag, Widget child) {
  return tag == null ? child : Hero(tag: tag, child: child);
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _formatTime(DateTime utc) {
  final local = utc.toLocal();
  return '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}';
}

String _formatHoursMinutes(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  return '$hours:${_twoDigits(minutes)}';
}

String _awakeningsLabel(int count) {
  return count == 1 ? 'התעוררות אחת' : '$count התעוררויות';
}

/// Even-hour marks (device local time, 2 hour steps) spanning [rangeStart, rangeEnd].
List<DateTime> _hourTicks(DateTime rangeStart, DateTime rangeEnd) {
  final localStart = rangeStart.toLocal();
  final localEnd = rangeEnd.toLocal();
  var tick = DateTime(
    localStart.year,
    localStart.month,
    localStart.day,
    localStart.hour - localStart.hour % 2,
  );
  if (tick.isBefore(localStart)) tick = tick.add(const Duration(hours: 2));
  final ticks = <DateTime>[];
  while (!tick.isAfter(localEnd)) {
    ticks.add(tick);
    tick = tick.add(const Duration(hours: 2));
  }
  return ticks;
}

/// Hebrew weekday names, indexed by [DateTime.weekday] (1 = Monday .. 7 = Sunday).
const _hebrewWeekdayNames = [
  'שני',
  'שלישי',
  'רביעי',
  'חמישי',
  'שישי',
  'שבת',
  'ראשון',
];

const _hebrewMonthNames = [
  'ינואר',
  'פברואר',
  'מרץ',
  'אפריל',
  'מאי',
  'יוני',
  'יולי',
  'אוגוסט',
  'ספטמבר',
  'אוקטובר',
  'נובמבר',
  'דצמבר',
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
    super.key,
    required this.rangeStart,
    required this.rangeEnd,
    required this.start,
    required this.end,
    required this.screenOnBlocks,
    required this.awakeningMarks,
    required this.breaks,
    required this.draggingStart,
    required this.draggingEnd,
    required this.fractionOf,
    required this.onDragStart,
    required this.onDragEnd,
    required this.onDragStartBegin,
    required this.onDragStartEnd,
    required this.onDragEndBegin,
    required this.onDragEndEnd,
    required this.onTapScreenOnBlock,
  });

  final DateTime rangeStart;
  final DateTime rangeEnd;
  final DateTime start;
  final DateTime end;
  final List<NightSegment> screenOnBlocks;
  final List<DateTime> awakeningMarks;
  final List<NightBreak> breaks;
  final bool draggingStart;
  final bool draggingEnd;
  final double Function(DateTime) fractionOf;
  final void Function(double deltaFraction) onDragStart;
  final void Function(double deltaFraction) onDragEnd;
  final VoidCallback onDragStartBegin;
  final ValueChanged<bool> onDragStartEnd;
  final VoidCallback onDragEndBegin;
  final ValueChanged<bool> onDragEndEnd;
  final void Function(NightSegment block) onTapScreenOnBlock;

  static const _trackHeight = 56.0;
  static const _handleWidth = 44.0;
  static const _labelHeight = 20.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const minimumWidth = 2 * _handleWidth;
        final width = math.max(constraints.maxWidth, minimumWidth);
        final startX = fractionOf(start) * width;
        final endX = fractionOf(end) * width;
        final split = ((startX + endX) / 2).clamp(
          _handleWidth,
          width - _handleWidth,
        );
        final startLeft = (startX - _handleWidth / 2).clamp(
          0.0,
          split - _handleWidth,
        );
        final endLeft = (endX - _handleWidth / 2).clamp(
          startLeft + _handleWidth,
          width - _handleWidth,
        );

        final startHandle = Positioned(
          key: const ValueKey('start-handle'),
          top: _labelHeight,
          left: startLeft.toDouble(),
          width: _handleWidth,
          height: _trackHeight + AppSpacing.xl,
          child: _Handle(
            lineOffset: startX - startLeft - _handleWidth / 2,
            onDragStart: onDragStartBegin,
            onDrag: (dx) => onDragStart(dx / width),
            onDragEnd: onDragStartEnd,
          ),
        );
        final endHandle = Positioned(
          key: const ValueKey('end-handle'),
          top: _labelHeight,
          left: endLeft.toDouble(),
          width: _handleWidth,
          height: _trackHeight + AppSpacing.xl,
          child: _Handle(
            lineOffset: endX - endLeft - _handleWidth / 2,
            onDragStart: onDragEndBegin,
            onDrag: (dx) => onDragEnd(dx / width),
            onDragEnd: onDragEndEnd,
          ),
        );

        final track = SizedBox(
          width: width,
          height: _trackHeight + AppSpacing.xl + _labelHeight,
          child: Stack(
            children: [
              Positioned(
                top: AppSpacing.md + _labelHeight,
                left: 0,
                right: 0,
                height: _trackHeight,
                child: CustomPaint(
                  painter: _TimelinePainter(
                    accent: Theme.of(context).colorScheme.primary,
                    screenOnFractions: screenOnBlocks
                        .map(
                          (b) => (fractionOf(b.startUtc), fractionOf(b.endUtc)),
                        )
                        .toList(),
                    awakeningFractions: awakeningMarks.map(fractionOf).toList(),
                    breakFractions: [
                      for (final pause in breaks)
                        (fractionOf(pause.startUtc), fractionOf(pause.endUtc)),
                    ],
                    selectionStartFraction: fractionOf(start),
                    selectionEndFraction: fractionOf(end),
                  ),
                ),
              ),
              for (final block in screenOnBlocks)
                Positioned(
                  top: AppSpacing.md + _labelHeight,
                  height: _trackHeight,
                  left: fractionOf(block.startUtc) * width,
                  width: math.max(
                    1.0,
                    (fractionOf(block.endUtc) - fractionOf(block.startUtc)) *
                        width,
                  ),
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => onTapScreenOnBlock(block),
                  ),
                ),
              if (draggingStart)
                Positioned(
                  top: 0,
                  left: (startX - 28).clamp(0.0, width - 56),
                  width: 56,
                  child: _HandleLabel(text: _formatTime(start)),
                ),
              if (draggingEnd)
                Positioned(
                  top: 0,
                  left: (endX - 28).clamp(0.0, width - 56),
                  width: 56,
                  child: _HandleLabel(text: _formatTime(end)),
                ),
              startHandle,
              endHandle,
            ],
          ),
        );
        if (width == constraints.maxWidth) return track;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: track,
        );
      },
    );
  }
}

class _HandleLabel extends StatelessWidget {
  const _HandleLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: reduceMotion(context) ? Duration.zero : AppDurations.fast,
      child: Text(
        text,
        key: ValueKey(text),
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.labelMedium,
      ),
    );
  }
}

class _Handle extends StatefulWidget {
  const _Handle({
    required this.lineOffset,
    required this.onDrag,
    required this.onDragStart,
    required this.onDragEnd,
  });

  final double lineOffset;
  final void Function(double dx) onDrag;
  final VoidCallback onDragStart;
  final ValueChanged<bool> onDragEnd;

  @override
  State<_Handle> createState() => _HandleState();
}

class _HandleState extends State<_Handle> with SingleTickerProviderStateMixin {
  late final AnimationController _scaleController;

  @override
  void initState() {
    super.initState();
    _scaleController = AnimationController(vsync: this);
  }

  @override
  void dispose() {
    _scaleController.dispose();
    super.dispose();
  }

  void _grab() {
    widget.onDragStart();
    HapticFeedback.lightImpact();
    if (reduceMotion(context)) {
      _scaleController.value = 1;
    } else {
      _scaleController.animateWith(
        SpringSimulation(gestureSpring, _scaleController.value, 1, 0),
      );
    }
  }

  void _release(bool completed) {
    widget.onDragEnd(completed);
    if (reduceMotion(context)) {
      _scaleController.value = 0;
    } else {
      _scaleController.animateTo(
        0,
        duration: AppDurations.base,
        curve: AppCurves.standard,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (_) => _grab(),
      onHorizontalDragUpdate: (details) => widget.onDrag(details.delta.dx),
      onHorizontalDragEnd: (_) => _release(true),
      onHorizontalDragCancel: () => _release(false),
      child: Center(
        child: Transform.translate(
          offset: Offset(widget.lineOffset, 0),
          child: AnimatedBuilder(
            animation: _scaleController,
            builder: (context, child) {
              return Transform.scale(
                scale: 1 + _scaleController.value * 0.15,
                child: child,
              );
            },
            child: Container(
              width: 6,
              height: _Timeline._trackHeight + AppSpacing.xl - AppSpacing.md,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyTimelineState extends StatelessWidget {
  const _EmptyTimelineState({super.key});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface
        .withValues(alpha: 0.5);
    return SizedBox(
      height: _Timeline._trackHeight + AppSpacing.xl + _Timeline._labelHeight,
      child: Center(
        child: Text(
          'לא נרשמה שינה',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: muted),
        ),
      ),
    );
  }
}

class _HourTicks extends StatelessWidget {
  const _HourTicks({
    required this.rangeStart,
    required this.rangeEnd,
    required this.fractionOf,
  });

  final DateTime rangeStart;
  final DateTime rangeEnd;
  final double Function(DateTime) fractionOf;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface
        .withValues(alpha: 0.5);
    final ticks = _hourTicks(rangeStart, rangeEnd);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return SizedBox(
          height: 16,
          child: Stack(
            children: [
              for (final tick in ticks)
                Positioned(
                  top: 0,
                  left: (fractionOf(tick) * width - 16).clamp(
                    0.0,
                    math.max(0.0, width - 32),
                  ),
                  width: 32,
                  child: Text(
                    _twoDigits(tick.hour),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(color: muted),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final pine = isDark ? AppColorsDark.pine : AppColorsLight.pine;
    final terracotta = Theme.of(context).colorScheme.primary;
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: AppSpacing.lg,
      runSpacing: AppSpacing.sm,
      children: [
        _LegendItem(color: pine, label: 'שינה'),
        _LegendItem(color: terracotta, label: 'המסך היה בשימוש'),
      ],
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface
        .withValues(alpha: 0.7);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: muted),
        ),
      ],
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.accent,
    required this.screenOnFractions,
    required this.awakeningFractions,
    required this.breakFractions,
    required this.selectionStartFraction,
    required this.selectionEndFraction,
  });

  final Color accent;
  final List<(double, double)> screenOnFractions;
  final List<double> awakeningFractions;
  final List<(double, double)> breakFractions;
  final double selectionStartFraction;
  final double selectionEndFraction;

  @override
  void paint(Canvas canvas, Size size) {
    final trackRect = Rect.fromLTWH(0, 0, size.width, size.height);
    final trackRRect = RRect.fromRectAndRadius(
      trackRect,
      const Radius.circular(AppRadii.card),
    );

    final background = Paint()..color = AppColorsLight.paper;
    canvas.drawRRect(trackRRect, background);
    final border = Paint()
      ..color = AppColorsLight.cardBorder
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawRRect(trackRRect.deflate(0.5), border);

    final selectionPaint = Paint()
      ..color = AppColorsLight.pine.withValues(alpha: 0.35);
    final selectionRect = Rect.fromLTWH(
      selectionStartFraction * size.width,
      0,
      (selectionEndFraction - selectionStartFraction) * size.width,
      size.height,
    );
    canvas.drawRect(selectionRect, selectionPaint);

    // Only the parts of each screen-on block that fall outside the sleep
    // selection are painted as terracotta bands; the part that overlaps the
    // selection is represented by a thin awakening mark instead.
    final screenOnPaint = Paint()..color = accent;
    for (final (startFraction, endFraction) in screenOnFractions) {
      final preEnd = math.min(endFraction, selectionStartFraction);
      if (startFraction < preEnd) {
        _drawScreenOnBand(canvas, screenOnPaint, startFraction, preEnd, size);
      }
      final postStart = math.max(startFraction, selectionEndFraction);
      if (postStart < endFraction) {
        _drawScreenOnBand(canvas, screenOnPaint, postStart, endFraction, size);
      }
    }

    final awakeningPaint = Paint()..color = accent;
    for (final fraction in awakeningFractions) {
      final tickRect = Rect.fromLTWH(
        fraction * size.width - 1.5,
        size.height * 0.2,
        3.0,
        size.height * 0.6,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(tickRect, const Radius.circular(1.5)),
        awakeningPaint,
      );
    }
    final marker = Paint()
      ..color = accent
      ..strokeWidth = 0;
    for (final (start, end) in breakFractions) {
      final left = start * size.width;
      final right = end * size.width;
      canvas.drawRect(
        Rect.fromLTRB(left, 1, right, size.height - 1),
        background,
      );
      for (final edge in [left, right]) {
        canvas.drawLine(Offset(edge, 1), Offset(edge, size.height - 1), marker);
      }
    }
  }

  void _drawScreenOnBand(
    Canvas canvas,
    Paint paint,
    double startFraction,
    double endFraction,
    Size size,
  ) {
    final rect = Rect.fromLTWH(
      startFraction * size.width,
      size.height * 0.3,
      math.max(2.0, (endFraction - startFraction) * size.width),
      size.height * 0.4,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _TimelinePainter oldDelegate) {
    if (oldDelegate.accent != accent) return true;
    return oldDelegate.screenOnFractions != screenOnFractions ||
        oldDelegate.awakeningFractions != awakeningFractions ||
        oldDelegate.breakFractions != breakFractions ||
        oldDelegate.selectionStartFraction != selectionStartFraction ||
        oldDelegate.selectionEndFraction != selectionEndFraction;
  }
}
