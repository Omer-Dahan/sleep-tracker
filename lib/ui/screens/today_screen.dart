import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/health_card_selection.dart';
import '../../core/scan_clock.dart';
import '../../core/usage_source.dart';
import '../../data/demo_seed.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/motion.dart';
import '../theme/tokens.dart';
import '../widgets/health_cards_section.dart';
import '../widgets/press_scale.dart';
import 'timeline_layout.dart';

class TodayScreen extends StatefulWidget {
  const TodayScreen({super.key, required this.repository, required this.usageSource, this.onOpenSettings});

  final NightRepository repository;
  final UsageSource usageSource;
  final VoidCallback? onOpenSettings;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  Night? _night;
  List<Night> _week = const [];
  List<NightSegment> _segments = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final night = await widget.repository.latestNight();
    final since = DateTime.now().subtract(const Duration(days: 6));
    final week = await widget.repository.nightsSince(DateTime(since.year, since.month, since.day));
    final segments = night?.id != null ? await widget.repository.segmentsForNight(night!.id!) : const <NightSegment>[];
    if (mounted) {
      setState(() {
        _night = night;
        _week = week;
        _segments = segments;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _night == null
                ? _EmptyState(
                    repository: widget.repository,
                    usageSource: widget.usageSource,
                    onRescanned: _load,
                  )
                : _TodayContent(
                    night: _night!,
                    week: _week,
                    segments: _segments,
                    repository: widget.repository,
                  ),
      ),
    );
  }
}

class _EmptyState extends StatefulWidget {
  const _EmptyState({required this.repository, required this.usageSource, required this.onRescanned});

  final NightRepository repository;
  final UsageSource usageSource;
  final VoidCallback onRescanned;

  @override
  State<_EmptyState> createState() => _EmptyStateState();
}

class _EmptyStateState extends State<_EmptyState> {
  DateTime? _lastScan;
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    _loadLastScan();
  }

  Future<void> _loadLastScan() async {
    final lastScan = await ScanClock.read();
    if (mounted) setState(() => _lastScan = lastScan);
  }

  Future<void> _rescan() async {
    setState(() => _scanning = true);
    try {
      await widget.repository.syncFromUsageSource(widget.usageSource);
      await ScanClock.record();
      final night = await widget.repository.latestNight();
      if (!mounted) return;
      await _loadLastScan();
      if (!mounted) return;
      if (night == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text(AppStrings.todayRescanNoWindowFound)),
        );
      } else {
        widget.onRescanned();
      }
    } on Exception {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(AppStrings.todayRescanFailed)),
      );
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final lastScanLabel = _lastScan == null
        ? AppStrings.todayLastScanNever
        : '${AppStrings.todayLastScanPrefix}${_formatTime(_lastScan!)}';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bedtime_outlined, size: 40, color: muted),
            const SizedBox(height: AppSpacing.lg),
            Text(
              AppStrings.todayPlaceholder,
              style: textTheme.bodyLarge?.copyWith(color: muted),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              AppStrings.todayPlaceholderExplanation,
              style: textTheme.bodyMedium?.copyWith(color: muted),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              lastScanLabel,
              style: textTheme.bodySmall?.copyWith(color: muted),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpacing.lg),
            TextButton(
              onPressed: _scanning ? null : _rescan,
              child: _scanning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text(AppStrings.todayRescanButton),
            ),
          ],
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

String _formatHoursMinutes(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  return '$hours:${_twoDigits(minutes)}';
}

String _awakeningsLabel(int count) {
  return count == 1 ? 'התעוררות אחת' : '$count התעוררויות';
}

/// Maps night [index]'s sleep duration (in minutes, within [minutesByDay])
/// onto a 0..1 bar-length proportion, scaled between the week's shortest and
/// longest night. [floor] is the minimum proportion a present night draws,
/// so the shortest night in a week with real spread still shows a visible
/// bar. A missing night (`null`) draws nothing, and a week with no spread at
/// all (a single night, or every present night the same length) draws every
/// present night at full length, since there is nothing to contrast.
double normalizeBarHeight(List<int?> minutesByDay, int index, {double floor = 0.25}) {
  final minutes = minutesByDay[index];
  if (minutes == null) return 0.0;

  final present = minutesByDay.whereType<int>().toList();
  final min = present.reduce((a, b) => a < b ? a : b);
  final max = present.reduce((a, b) => a > b ? a : b);
  if (max == min) return 1.0;

  return floor + (1 - floor) * (minutes - min) / (max - min);
}

/// Formats the average bedtime across [week] as `HH:mm`, averaging on the
/// continuous night axis (see [bedtimeMinutesOnNightAxis]) so bedtimes
/// either side of midnight (23:30, 00:30) average to a time near midnight
/// rather than near noon. Returns the empty-week placeholder when [week]
/// has no nights.
String averageBedtimeLabel(List<Night> week) {
  if (week.isEmpty) return '–';

  const minutesPerDay = 24 * 60;
  final average =
      week.map((n) => bedtimeMinutesOnNightAxis(n.startUtc)).reduce((a, b) => a + b) / week.length;
  final bedtime = Duration(minutes: average.round() % minutesPerDay);
  return '${_twoDigits(bedtime.inHours)}:${_twoDigits(bedtime.inMinutes.remainder(60))}';
}

/// Where a night's sensor-corroboration numbers (as stored on [Night] by
/// [NightRepository.applyCorroboration]) land for the hero line's status
/// word: a night never checked, or checked but with too little overlap and
/// too low confidence to call either way, reads the same as "no data" so the
/// line never claims more than it knows.
enum _CorroborationStatus { supported, conflict, noData }

_CorroborationStatus _corroborationStatusOf(Night night) {
  if (night.sensorSupported == true) return _CorroborationStatus.supported;
  if (night.sensorConflict == true) return _CorroborationStatus.conflict;
  return _CorroborationStatus.noData;
}

/// Hebrew weekday names, indexed by `now.weekday - 1` (Monday = index 0).
const _headerWeekdayNames = ['שני', 'שלישי', 'רביעי', 'חמישי', 'שישי', 'שבת', 'ראשון'];

const _headerMonthNames = [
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

/// Midpoints of the recorded gaps between consecutive sleep [segments],
/// clipped to [night]'s own window, used to mark awakenings on the night
/// band. Derived from the same stored segments as [Night.awakenings] itself,
/// so the marks and the hero line's count can never disagree.
List<DateTime> _awakeningMarksFor(Night night, List<NightSegment> segments) {
  if (night.awakenings == 0) return const [];
  final sorted = [...segments]..sort((a, b) => a.startUtc.compareTo(b.startUtc));
  final marks = <DateTime>[];
  for (var i = 0; i < sorted.length - 1; i++) {
    final gapStart = sorted[i].endUtc;
    final gapEnd = sorted[i + 1].startUtc;
    if (gapStart.isBefore(gapEnd)) {
      marks.add(gapStart.add(gapEnd.difference(gapStart) ~/ 2));
    }
  }
  return marks.take(night.awakenings).toList();
}

class _TodayContent extends StatelessWidget {
  const _TodayContent({
    required this.night,
    required this.week,
    required this.segments,
    required this.repository,
  });

  final Night night;
  final List<Night> week;
  final List<NightSegment> segments;
  final NightRepository repository;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final ink = Theme.of(context).colorScheme.onSurface;
    final muted = ink.withValues(alpha: 0.6);
    final hairline =
        Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;

    final duration = night.duration;
    final statusLabel = switch (_corroborationStatusOf(night)) {
      _CorroborationStatus.supported => AppStrings.todaySensorSupported,
      _CorroborationStatus.conflict => AppStrings.todaySensorConflict,
      _CorroborationStatus.noData => AppStrings.todaySensorNoData,
    };
    final summaryLine =
        '${_formatTime(night.startUtc)} עד ${_formatTime(night.endUtc)} · ${_awakeningsLabel(night.awakenings)} · $statusLabel';

    var avgDuration = '–';
    var avgAwakenings = '–';
    if (week.isNotEmpty) {
      final durationMinutes = week.map((n) => n.duration.inMinutes).reduce((a, b) => a + b) / week.length;
      avgDuration = _formatHoursMinutes(Duration(minutes: durationMinutes.round()));

      final awakenings = week.map((n) => n.awakenings).reduce((a, b) => a + b) / week.length;
      avgAwakenings =
          awakenings == awakenings.roundToDouble() ? awakenings.toStringAsFixed(0) : awakenings.toStringAsFixed(1);
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(AppSpacing.xl, AppSpacing.lg, AppSpacing.xl, AppSpacing.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _HeaderRow(now: DateTime.now()),
          const SizedBox(height: AppSpacing.xxl),
          _NightBand(night: night, segments: segments),
          const SizedBox(height: AppSpacing.xl),
          Text(
            AppStrings.todaySleepDuration,
            textAlign: TextAlign.center,
            style: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w500, fontSize: 13, color: muted),
          ),
          const SizedBox(height: AppSpacing.xs),
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: duration.inMinutes.toDouble()),
            duration: reduceMotion(context) ? Duration.zero : AppDurations.counter,
            curve: AppCurves.counter,
            builder: (context, minutes, _) => Text(
              _formatHoursMinutes(Duration(minutes: minutes.round())),
              textAlign: TextAlign.center,
              style: textTheme.displayLarge?.copyWith(
                fontSize: 64,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            summaryLine,
            textAlign: TextAlign.center,
            style: TextStyle(fontFamily: AppFonts.body, fontSize: 15, color: muted),
          ),
          const SizedBox(height: AppSpacing.xl),
          Divider(height: 1, thickness: 1, color: hairline),
          _FadeSlideIn(
            delay: Duration.zero,
            child: _NightOpenRow(night: night, repository: repository),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.lg),
            child: Text(
              AppStrings.todayDragHint,
              style: TextStyle(fontFamily: AppFonts.body, fontSize: 12, color: muted),
            ),
          ),
          _WeekBars(week: week, ink: ink),
          const SizedBox(height: AppSpacing.xl),
          Divider(height: 1, thickness: 1, color: hairline),
          const SizedBox(height: AppSpacing.lg),
          _StatRow(label: AppStrings.todayAvgBedtime, value: averageBedtimeLabel(week), ink: ink, muted: muted),
          const SizedBox(height: AppSpacing.md),
          _StatRow(label: AppStrings.todayAvgDuration, value: avgDuration, ink: ink, muted: muted),
          const SizedBox(height: AppSpacing.md),
          _StatRow(label: AppStrings.todayAvgAwakenings, value: avgAwakenings, ink: ink, muted: muted),
          const SizedBox(height: AppSpacing.xl),
          Divider(height: 1, thickness: 1, color: hairline),
          const SizedBox(height: AppSpacing.lg),
          _FadeSlideIn(
            delay: const Duration(milliseconds: 120),
            child: HealthCardsSection(night: night, week: week),
          ),
        ],
      ),
    );
  }
}

/// The screen's header: the wordmark on the right, today's Hebrew date on
/// the left.
class _HeaderRow extends StatelessWidget {
  const _HeaderRow({required this.now});

  final DateTime now;

  String get _dateLabel =>
      'יום ${_headerWeekdayNames[now.weekday - 1]}, ${now.day} ב${_headerMonthNames[now.month - 1]}';

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final muted = ink.withValues(alpha: 0.6);
    return SizedBox(
      height: 32,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            AppStrings.appName,
            style: TextStyle(fontFamily: AppFonts.heading, fontWeight: FontWeight.w700, fontSize: 20, color: ink),
          ),
          if (kSeedDemo)
            const Padding(
              padding: EdgeInsets.only(right: AppSpacing.sm),
              child: Chip(label: Text('נתוני הדגמה'), visualDensity: VisualDensity.compact),
            ),
          Expanded(
            child: Text(
              _dateLabel,
              textAlign: TextAlign.left,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: AppFonts.body, fontSize: 14, color: muted),
            ),
          ),
        ],
      ),
    );
  }
}

/// The night band: a fixed 22:00-to-07:00 axis with hour ticks, the night's
/// sleep window as a solid bar, its awakenings as ticks inside that bar, and
/// the two clock times at the bar's ends.
class _NightBand extends StatelessWidget {
  const _NightBand({required this.night, required this.segments});

  final Night night;
  final List<NightSegment> segments;

  static const _axisHours = 9;
  static const _hourOffsets = [0, 2, 4, 6, 8];
  static const _hourLabels = ['22', '00', '02', '04', '06'];

  DateTime get _axisStart {
    final local = night.startUtc.toLocal();
    final eveningDate = local.hour < 12
        ? DateTime(local.year, local.month, local.day).subtract(const Duration(days: 1))
        : DateTime(local.year, local.month, local.day);
    return eveningDate.add(const Duration(hours: 22));
  }

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final hairline =
        Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;
    final pine = Theme.of(context).colorScheme.secondary;
    final terracotta = Theme.of(context).colorScheme.primary;

    final axisStart = _axisStart;
    final axisEnd = axisStart.add(const Duration(hours: _axisHours));
    final startFraction = fractionOfTime(night.startUtc, axisStart, axisEnd);
    final endFraction = fractionOfTime(night.endUtc, axisStart, axisEnd);
    final awakeningFractions =
        _awakeningMarksFor(night, segments).map((t) => fractionOfTime(t, axisStart, axisEnd)).toList();
    final tickFractions = _hourOffsets.map((h) => h / _axisHours).toList();

    final timeLabelStyle = TextStyle(
      fontFamily: AppFonts.body,
      fontSize: 12,
      color: muted,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return SizedBox(
          height: 60,
          child: Stack(
            children: [
              for (var i = 0; i < _hourOffsets.length; i++)
                Positioned(
                  top: 0,
                  left: (tickFractions[i] * width - 12).clamp(0.0, width - 24),
                  width: 24,
                  child: Text(
                    _hourLabels[i],
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    style: TextStyle(
                      fontFamily: AppFonts.body,
                      fontSize: 11,
                      color: muted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              Positioned(
                top: 22,
                left: 0,
                right: 0,
                height: 14,
                child: CustomPaint(
                  painter: _NightBandPainter(
                    startFraction: startFraction,
                    endFraction: endFraction,
                    awakeningFractions: awakeningFractions,
                    tickFractions: tickFractions,
                    axisColor: hairline,
                    barColor: pine,
                    awakeningColor: terracotta,
                  ),
                ),
              ),
              Positioned(
                top: 42,
                left: (startFraction * width - 20).clamp(0.0, width - 40),
                width: 40,
                child: Text(
                  _formatTime(night.startUtc),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  style: timeLabelStyle,
                ),
              ),
              Positioned(
                top: 42,
                left: (endFraction * width - 20).clamp(0.0, width - 40),
                width: 40,
                child: Text(
                  _formatTime(night.endUtc),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  style: timeLabelStyle,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _NightBandPainter extends CustomPainter {
  _NightBandPainter({
    required this.startFraction,
    required this.endFraction,
    required this.awakeningFractions,
    required this.tickFractions,
    required this.axisColor,
    required this.barColor,
    required this.awakeningColor,
  });

  final double startFraction;
  final double endFraction;
  final List<double> awakeningFractions;
  final List<double> tickFractions;
  final Color axisColor;
  final Color barColor;
  final Color awakeningColor;

  @override
  void paint(Canvas canvas, Size size) {
    final axisY = size.height / 2;
    final axisPaint = Paint()
      ..color = axisColor
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, axisY), Offset(size.width, axisY), axisPaint);

    const tickHalfHeight = 3.0;
    for (final fraction in tickFractions) {
      final x = fraction * size.width;
      canvas.drawLine(Offset(x, axisY - tickHalfHeight), Offset(x, axisY + tickHalfHeight), axisPaint);
    }

    final barPaint = Paint()..color = barColor;
    final barRect = Rect.fromLTRB(startFraction * size.width, 0, endFraction * size.width, size.height);
    canvas.drawRect(barRect, barPaint);

    final awakeningPaint = Paint()..color = awakeningColor;
    for (final fraction in awakeningFractions) {
      final x = fraction * size.width;
      canvas.drawRect(Rect.fromLTWH(x - 1, 0, 2, size.height), awakeningPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _NightBandPainter oldDelegate) =>
      oldDelegate.startFraction != startFraction ||
      oldDelegate.endFraction != endFraction ||
      oldDelegate.awakeningFractions != awakeningFractions ||
      oldDelegate.axisColor != axisColor ||
      oldDelegate.barColor != barColor ||
      oldDelegate.awakeningColor != awakeningColor;
}

class _NightOpenRow extends StatelessWidget {
  const _NightOpenRow({required this.night, required this.repository});

  final Night night;
  final NightRepository repository;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);

    return PressScale(
      child: InkWell(
        onTap: () {
          Navigator.of(context).push(
            nightScreenRoute(context, night: night, repository: repository),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
          child: Row(
            children: [
              Expanded(child: Text(AppStrings.todayLastNightTitle, style: textTheme.bodyLarge)),
              const SizedBox(width: AppSpacing.sm),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Icon(Icons.chevron_left, color: muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.label, required this.value, required this.ink, required this.muted});

  final String label;
  final String value;
  final Color ink;
  final Color muted;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          value,
          style: TextStyle(
            fontFamily: AppFonts.body,
            fontWeight: FontWeight.w600,
            fontSize: 20,
            color: ink,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Text(
            label,
            textAlign: TextAlign.left,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontFamily: AppFonts.body, fontSize: 15, color: muted),
          ),
        ),
      ],
    );
  }
}

class _WeekBars extends StatelessWidget {
  const _WeekBars({required this.week, required this.ink});

  final List<Night> week;
  final Color ink;

  static const _weekdayLabels = ['א', 'ב', 'ג', 'ד', 'ה', 'ו', 'ש'];

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final days = List.generate(7, (i) => DateTime(today.year, today.month, today.day).subtract(Duration(days: 6 - i)));
    final nightsByDay = days.map((day) {
      return week.where((n) {
        final start = n.startUtc.toLocal();
        return start.year == day.year && start.month == day.month && start.day == day.day;
      }).firstOrNull;
    }).toList();
    final minutesByDay = nightsByDay.map((n) => n?.duration.inMinutes).toList();

    final present = minutesByDay.whereType<int>().toList();
    int? shortestMinutes;
    var hasSpread = false;
    if (present.isNotEmpty) {
      final min = present.reduce((a, b) => a < b ? a : b);
      final max = present.reduce((a, b) => a > b ? a : b);
      shortestMinutes = min;
      hasSpread = max != min;
    }

    return Column(
      children: [
        for (var i = 0; i < 7; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.sm),
          _WeekBarRow(
            index: i,
            weekdayLabel: _weekdayLabels[days[i].weekday % 7],
            night: nightsByDay[i],
            proportion: normalizeBarHeight(minutesByDay, i),
            isShortest: hasSpread && minutesByDay[i] != null && minutesByDay[i] == shortestMinutes,
            ink: ink,
          ),
        ],
      ],
    );
  }
}

/// A week-bar row whose bar grows from zero to [proportion] of the track
/// width, anchored at the track's right edge (the axis, next to the weekday
/// letter) and growing toward the left, after a stagger of 30ms per [index].
/// Appears at full length instantly under reduced motion.
class _WeekBarRow extends StatefulWidget {
  const _WeekBarRow({
    required this.index,
    required this.weekdayLabel,
    required this.night,
    required this.proportion,
    required this.isShortest,
    required this.ink,
  });

  final int index;
  final String weekdayLabel;
  final Night? night;
  final double proportion;
  final bool isShortest;
  final Color ink;

  @override
  State<_WeekBarRow> createState() => _WeekBarRowState();
}

class _WeekBarRowState extends State<_WeekBarRow> {
  bool _started = false;

  @override
  void initState() {
    super.initState();
    final delay = Duration(milliseconds: 30 * widget.index);
    if (delay == Duration.zero) {
      _started = true;
    } else {
      Future.delayed(delay, () {
        if (mounted) setState(() => _started = true);
      });
    }
  }

  Widget _bar(double factor, Color color) {
    return Align(
      alignment: Alignment.centerRight,
      child: FractionallySizedBox(
        widthFactor: factor.clamp(0.0, 1.0),
        alignment: Alignment.centerRight,
        child: Container(height: 6, color: color),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final muted = widget.ink.withValues(alpha: 0.6);
    final barColor =
        widget.isShortest ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.secondary;
    final reduced = reduceMotion(context);
    final target = widget.proportion.clamp(0.0, 1.0);
    final value = widget.night == null ? '–' : _formatHoursMinutes(widget.night!.duration);

    return SizedBox(
      height: 22,
      child: Row(
        children: [
          SizedBox(
            width: 20,
            child: Text(
              widget.weekdayLabel,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.clip,
              style: TextStyle(fontFamily: AppFonts.body, fontSize: 14, color: widget.ink),
            ),
          ),
          Expanded(
            child: widget.night == null
                ? const SizedBox.shrink()
                : reduced
                    ? _bar(target, barColor)
                    : TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: _started ? target : 0),
                        duration: AppDurations.slow,
                        curve: AppCurves.enter,
                        builder: (context, factor, _) => _bar(factor, barColor),
                      ),
          ),
          SizedBox(
            width: 48,
            child: Text(
              value,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.clip,
              style: TextStyle(
                fontFamily: AppFonts.body,
                fontSize: 14,
                color: muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fades a child in from 0 to 1 opacity with an 8px upward slide, after [delay].
/// Appears instantly under reduced motion.
class _FadeSlideIn extends StatefulWidget {
  const _FadeSlideIn({required this.delay, required this.child});

  final Duration delay;
  final Widget child;

  @override
  State<_FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<_FadeSlideIn> {
  bool _started = false;

  @override
  void initState() {
    super.initState();
    if (widget.delay == Duration.zero) {
      _started = true;
    } else {
      Future.delayed(widget.delay, () {
        if (mounted) setState(() => _started = true);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (reduceMotion(context)) return widget.child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: _started ? 1.0 : 0.0),
      duration: AppDurations.slow,
      curve: AppCurves.enter,
      child: widget.child,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, 8 * (1 - t)), child: child),
      ),
    );
  }
}
