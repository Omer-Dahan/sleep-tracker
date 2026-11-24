import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app.dart';
import '../../core/error_log.dart';
import '../../core/health_card_selection.dart';
import '../../core/nap.dart';
import '../../core/scan_clock.dart';
import '../../core/sensor_source.dart';
import '../../core/usage_source.dart';
import '../../data/demo_seed.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/motion.dart';
import '../theme/tokens.dart';
import '../widgets/health_cards_section.dart';
import '../widgets/press_scale.dart';
import 'nap_screen.dart';
import 'timeline_layout.dart';

class TodayScreen extends StatefulWidget {
  const TodayScreen({
    super.key,
    required this.repository,
    required this.usageSource,
    this.sensorSource,
    this.napRepository,
    this.onOpenSettings,
  });

  final NightRepository repository;
  final UsageSource usageSource;
  final SensorSource? sensorSource;
  final NapRepository? napRepository;
  final VoidCallback? onOpenSettings;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> with WidgetsBindingObserver {
  late final NapRepository _napRepository = widget.napRepository ?? InMemoryNapRepository();

  Night? _night;
  List<({DateTime day, Night? night})> _week = const [];
  int _loadVersion = 0;
  List<NightSegment> _segments = const [];
  Nap? _todayNap;
  bool _loading = true;

  bool _reloadInFlight = false;
  String? _pendingReloadReason;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.repository.corrections.addListener(_onCorrectionsChanged);
    widget.repository.nightChanges.addListener(_onNightChanged);
    _load();
  }

  @override
  void didUpdateWidget(covariant TodayScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      oldWidget.repository.corrections.removeListener(_onCorrectionsChanged);
      oldWidget.repository.nightChanges.removeListener(_onNightChanged);
      widget.repository.corrections.addListener(_onCorrectionsChanged);
      widget.repository.nightChanges.addListener(_onNightChanged);
      _load();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.repository.corrections.removeListener(_onCorrectionsChanged);
    widget.repository.nightChanges.removeListener(_onNightChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _reload('resumed');
  }

  void _onCorrectionsChanged() => _reload('correction');

  void _onNightChanged() => _reload('night_written');

  /// Triggers a reload for [reason], tracing it so a later report can tell
  /// why. While one reload is already in flight, remembers the latest
  /// reason instead of starting another, so a burst of events (e.g. a sync
  /// that writes several nights) collapses into a single trailing reload.
  void _reload(String reason) {
    if (_reloadInFlight) {
      _pendingReloadReason = reason;
      return;
    }
    _reloadInFlight = true;
    ErrorLog.instance.trace('today.reload', 'reason=$reason');
    _load()
        .catchError((Object error) {
          ErrorLog.instance.trace('today.reload_failed', 'reason=$reason error=$error');
        })
        .whenComplete(() {
          _reloadInFlight = false;
          final pending = _pendingReloadReason;
          _pendingReloadReason = null;
          if (pending != null) _reload(pending);
        });
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    final repository = widget.repository;
    final today = DateTime.now();
    final days = List.generate(7, (i) => DateTime(today.year, today.month, today.day - 6 + i, 12));
    final night = await repository.latestNight();
    final week = await Future.wait(days.map((day) async =>
        (day: day, night: await repository.nightForSleepDate(day))));
    ErrorLog.instance.trace(
      'today.nights.query',
      'from=${sleepDateKey(days.first)} to=${sleepDateKey(days.last)} '
      'count=${week.where((entry) => entry.night != null).length} latest_id=${night?.id}',
    );
    final segments = night?.id != null ? await repository.segmentsForNight(night!.id!) : const <NightSegment>[];
    final todayNaps = await _napRepository.napsOn(DateTime.now());
    if (mounted && version == _loadVersion) {
      setState(() {
        _night = night;
        _week = week;
        _segments = segments;
        _todayNap = todayNaps.isEmpty ? null : todayNaps.last;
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
                    sensorSource: widget.sensorSource,
                    onRescanned: _load,
                    todayNap: _todayNap,
                  )
                : _TodayContent(
                    night: _night!,
                    week: _week,
                    segments: _segments,
                    repository: widget.repository,
                    todayNap: _todayNap,
                  ),
      ),
    );
  }
}

class _EmptyState extends StatefulWidget {
  const _EmptyState({
    required this.repository,
    required this.usageSource,
    this.sensorSource,
    required this.onRescanned,
    required this.todayNap,
  });

  final NightRepository repository;
  final UsageSource usageSource;
  final SensorSource? sensorSource;
  final VoidCallback onRescanned;
  final Nap? todayNap;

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
      final tracedBefore = ErrorLog.instance.lines.length;
      await widget.repository.syncFromUsageSource(
        widget.usageSource,
        sensorSource: widget.sensorSource,
      );
      await ScanClock.record();
      final night = await widget.repository.latestNight();
      if (!mounted) return;
      await _loadLastScan();
      if (!mounted) return;
      if (night == null) {
        final rejectedForMotion = ErrorLog.instance.lines
            .skip(tracedBefore)
            .any((line) => line.contains('sleep.start.motion_rejected'));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              rejectedForMotion
                  ? AppStrings.todayRescanRejectedMotion
                  : AppStrings.todayRescanNoWindowFound,
            ),
          ),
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
            if (widget.todayNap != null) ...[
              const SizedBox(height: AppSpacing.lg),
              Text(
                AppStrings.todayNapToday(widget.todayNap!.duration.inMinutes),
                style: textTheme.bodyMedium?.copyWith(color: muted),
                textAlign: TextAlign.center,
              ),
            ],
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
  final minutes = _averageBedtimeMinutes(week);
  if (minutes == null) return '–';
  final bedtime = Duration(minutes: minutes);
  return '${_twoDigits(bedtime.inHours)}:${_twoDigits(bedtime.inMinutes.remainder(60))}';
}

/// The numeric minute-of-day (0..1439) backing [averageBedtimeLabel], shared
/// with the hero stat row's count-up animation so both read off the same
/// number.
int? _averageBedtimeMinutes(List<Night> week) {
  if (week.isEmpty) return null;

  const minutesPerDay = 24 * 60;
  final average =
      week.map((n) => bedtimeMinutesOnNightAxis(n.startUtc)).reduce((a, b) => a + b) / week.length;
  return average.round() % minutesPerDay;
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
/// band. Derived from the same stored segments as [Night.detectedAwakenings] itself,
/// so these marks reflect the detected awakenings.
List<DateTime> _awakeningMarksFor(Night night, List<NightSegment> segments) {
  if (night.detectedAwakenings == 0) return const [];
  final sorted = [...segments]..sort((a, b) => a.startUtc.compareTo(b.startUtc));
  final marks = <DateTime>[];
  for (var i = 0; i < sorted.length - 1; i++) {
    final gapStart = sorted[i].endUtc;
    final gapEnd = sorted[i + 1].startUtc;
    if (gapStart.isBefore(gapEnd)) {
      marks.add(gapStart.add(gapEnd.difference(gapStart) ~/ 2));
    }
  }
  return marks.take(night.detectedAwakenings).toList();
}

/// The entrance choreography's timing, all as offsets in milliseconds within
/// the sequence's fixed [totalMs] span. One [AnimationController] of that
/// duration drives every stage below through [_stage].
class _Entrance {
  static const totalMs = 900;

  static const axisFadeEnd = 160;

  static const bandGrowEnd = 420;
  static const awakeningStagger = 40;
  static const awakeningDuration = 160;

  static const heroCountEnd = 700;
  static const heroScaleEnd = 300;

  static const summaryStart = 80;
  static const summaryEnd = 300;

  static const weekBarsStart = 200;
  static const weekBarStagger = 45;
  static const weekBarDuration = 260;
  static const weekLabelDelay = 60;
  static const weekLabelDuration = 150;

  static const statsStart = 380;
  static const statStagger = 60;
  static const statDuration = 400;

  static const tipStart = 680;
  static const tipEnd = 900;
}

/// The eased progress (0..1) of a stage spanning [startMs] to [endMs] within
/// the entrance sequence, given the sequence's own overall progress [t]
/// (0..1). At `t == 1` every stage resolves to `1`, regardless of [curve],
/// which is what lets reduced motion simply jump the driving controller to
/// its end value and render every stage's final state on the first frame.
double _stage(double t, int startMs, int endMs, Curve curve) {
  final begin = (startMs / _Entrance.totalMs).clamp(0.0, 1.0);
  final end = (endMs / _Entrance.totalMs).clamp(0.0, 1.0);
  return Interval(begin, end, curve: curve).transform(t.clamp(0.0, 1.0));
}

class _TodayContent extends StatefulWidget {
  const _TodayContent({
    required this.night,
    required this.week,
    required this.segments,
    required this.repository,
    required this.todayNap,
  });

  final Night night;
  final List<({DateTime day, Night? night})> week;
  final List<NightSegment> segments;
  final NightRepository repository;
  final Nap? todayNap;

  @override
  State<_TodayContent> createState() => _TodayContentState();
}

class _TodayContentState extends State<_TodayContent> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: _Entrance.totalMs));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (reduceMotion(context)) {
      _controller.value = 1.0;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final ink = Theme.of(context).colorScheme.onSurface;
    final muted = ink.withValues(alpha: 0.6);
    final hairline =
        Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;

    final night = widget.night;
    final week = widget.week.map((entry) => entry.night).nonNulls.toList();

    final duration = night.duration;
    final statusLabel = switch (_corroborationStatusOf(night)) {
      _CorroborationStatus.supported => AppStrings.todaySensorSupported,
      _CorroborationStatus.conflict => AppStrings.todaySensorConflict,
      _CorroborationStatus.noData => AppStrings.todaySensorNoData,
    };
    final summaryLine =
        '${_formatTime(night.startUtc)} עד ${_formatTime(night.endUtc)} · ${_awakeningsLabel(night.awakenings)} · $statusLabel';

    double? avgDurationMinutes;
    double? avgAwakenings;
    if (week.isNotEmpty) {
      avgDurationMinutes = week.map((n) => n.duration.inMinutes).reduce((a, b) => a + b) / week.length;
      avgAwakenings = week.map((n) => n.awakenings).reduce((a, b) => a + b) / week.length;
    }
    final avgBedtimeMinutes = _averageBedtimeMinutes(week);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(AppSpacing.xl, AppSpacing.lg, AppSpacing.xl, AppSpacing.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _HeaderRow(now: DateTime.now()),
          const SizedBox(height: AppSpacing.xxl),
          _NightBand(night: night, segments: widget.segments, controller: _controller),
          const SizedBox(height: AppSpacing.xl),
          Text(
            AppStrings.todaySleepDuration,
            textAlign: TextAlign.center,
            style: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w500, fontSize: 13, color: muted),
          ),
          const SizedBox(height: AppSpacing.xs),
          AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final countT = _stage(_controller.value, 0, _Entrance.heroCountEnd, AppCurves.counter);
              final scaleT = _stage(_controller.value, 0, _Entrance.heroScaleEnd, AppCurves.counter);
              final minutes = duration.inMinutes * countT;
              final scale = 1.02 + (1.0 - 1.02) * scaleT;
              return Transform.scale(
                scale: scale,
                child: Text(
                  _formatHoursMinutes(Duration(minutes: minutes.round())),
                  textAlign: TextAlign.center,
                  style: textTheme.displayLarge?.copyWith(
                    fontSize: 64,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: AppSpacing.sm),
          AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final t = _stage(_controller.value, _Entrance.summaryStart, _Entrance.summaryEnd, AppCurves.enter);
              return Opacity(opacity: t, child: Transform.translate(offset: Offset(0, 6 * (1 - t)), child: child));
            },
            child: Text(
              summaryLine,
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: AppFonts.body, fontSize: 15, color: muted),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Divider(height: 1, thickness: 1, color: hairline),
          _FadeSlideIn(
            delay: Duration.zero,
            child: _NightOpenRow(night: night, repository: widget.repository),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.lg),
            child: Text(
              AppStrings.todayDragHint,
              style: TextStyle(fontFamily: AppFonts.body, fontSize: 12, color: muted),
            ),
          ),
          _WeekBars(week: widget.week, ink: ink, controller: _controller, repository: widget.repository),
          const SizedBox(height: AppSpacing.xl),
          Divider(height: 1, thickness: 1, color: hairline),
          const SizedBox(height: AppSpacing.lg),
          _StatRow(
            controller: _controller,
            index: 0,
            label: AppStrings.todayAvgBedtime,
            targetValue: avgBedtimeMinutes?.toDouble(),
            formatter: (m) {
              final bedtime = Duration(minutes: m.round());
              return '${_twoDigits(bedtime.inHours)}:${_twoDigits(bedtime.inMinutes.remainder(60))}';
            },
            ink: ink,
            muted: muted,
          ),
          const SizedBox(height: AppSpacing.md),
          _StatRow(
            controller: _controller,
            index: 1,
            label: AppStrings.todayAvgDuration,
            targetValue: avgDurationMinutes,
            formatter: (m) => _formatHoursMinutes(Duration(minutes: m.round())),
            ink: ink,
            muted: muted,
          ),
          const SizedBox(height: AppSpacing.md),
          _StatRow(
            controller: _controller,
            index: 2,
            label: AppStrings.todayAvgAwakenings,
            targetValue: avgAwakenings,
            formatter: (v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1),
            ink: ink,
            muted: muted,
          ),
          const SizedBox(height: AppSpacing.xl),
          Divider(height: 1, thickness: 1, color: hairline),
          const SizedBox(height: AppSpacing.lg),
          if (widget.todayNap != null) ...[
            Text(
              AppStrings.todayNapToday(widget.todayNap!.duration.inMinutes),
              style: TextStyle(fontFamily: AppFonts.body, fontSize: 15, color: muted),
            ),
            const SizedBox(height: AppSpacing.lg),
          ],
          AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final t = _stage(_controller.value, _Entrance.tipStart, _Entrance.tipEnd, AppCurves.enter);
              return Opacity(opacity: t, child: Transform.translate(offset: Offset(0, 8 * (1 - t)), child: child));
            },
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
            style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 20, color: ink),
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
  const _NightBand({required this.night, required this.segments, required this.controller});

  final Night night;
  final List<NightSegment> segments;
  final Animation<double> controller;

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
        return AnimatedBuilder(
          animation: controller,
          builder: (context, _) {
            final t = controller.value;
            final axisOpacity = _stage(t, 0, _Entrance.axisFadeEnd, AppCurves.enter);
            final barGrowT = _stage(t, 0, _Entrance.bandGrowEnd, AppCurves.counter);
            final animatedEndFraction = startFraction + (endFraction - startFraction) * barGrowT;
            final barSpan = endFraction - startFraction;
            final awakeningProgress = awakeningFractions.asMap().entries.map((entry) {
              final along = barSpan == 0 ? 0.0 : ((entry.value - startFraction) / barSpan).clamp(0.0, 1.0);
              final passMs = along * _Entrance.bandGrowEnd;
              final startMs = passMs + entry.key * _Entrance.awakeningStagger;
              return _stage(t, startMs.round(), (startMs + _Entrance.awakeningDuration).round(), AppCurves.enter);
            }).toList();

            return SizedBox(
              height: 60,
              child: Stack(
                children: [
                  for (var i = 0; i < _hourOffsets.length; i++)
                    Positioned(
                      top: 0,
                      left: (tickFractions[i] * width - 12).clamp(0.0, width - 24),
                      width: 24,
                      child: Opacity(
                        opacity: axisOpacity,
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
                    ),
                  Positioned(
                    top: 22,
                    left: 0,
                    right: 0,
                    height: 14,
                    child: CustomPaint(
                      painter: _NightBandPainter(
                        startFraction: startFraction,
                        endFraction: animatedEndFraction,
                        awakeningFractions: awakeningFractions,
                        awakeningProgress: awakeningProgress,
                        tickFractions: tickFractions,
                        axisColor: hairline,
                        barColor: pine,
                        awakeningColor: terracotta,
                        axisOpacity: axisOpacity,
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
      },
    );
  }
}

class _NightBandPainter extends CustomPainter {
  _NightBandPainter({
    required this.startFraction,
    required this.endFraction,
    required this.awakeningFractions,
    required this.awakeningProgress,
    required this.tickFractions,
    required this.axisColor,
    required this.barColor,
    required this.awakeningColor,
    required this.axisOpacity,
  });

  final double startFraction;
  final double endFraction;
  final List<double> awakeningFractions;
  final List<double> awakeningProgress;
  final List<double> tickFractions;
  final Color axisColor;
  final Color barColor;
  final Color awakeningColor;
  final double axisOpacity;

  @override
  void paint(Canvas canvas, Size size) {
    final axisY = size.height / 2;
    final axisPaint = Paint()
      ..color = axisColor.withValues(alpha: axisColor.a * axisOpacity)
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
    for (var i = 0; i < awakeningFractions.length; i++) {
      final x = awakeningFractions[i] * size.width;
      final progress = awakeningProgress[i];
      final rect = Rect.fromLTWH(x - 1, 0, 2, size.height);
      final scaled = Rect.fromCenter(center: rect.center, width: rect.width * progress, height: rect.height * progress);
      canvas.drawRect(scaled, awakeningPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _NightBandPainter oldDelegate) =>
      oldDelegate.startFraction != startFraction ||
      oldDelegate.endFraction != endFraction ||
      oldDelegate.awakeningFractions != awakeningFractions ||
      oldDelegate.awakeningProgress != awakeningProgress ||
      oldDelegate.axisColor != axisColor ||
      oldDelegate.barColor != barColor ||
      oldDelegate.awakeningColor != awakeningColor ||
      oldDelegate.axisOpacity != axisOpacity;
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

/// A stat row whose value counts up from 0 to [targetValue] (via [formatter])
/// starting at [index]'s offset within the entrance sequence. A `null`
/// [targetValue] renders the empty-week placeholder with no animation.
class _StatRow extends StatelessWidget {
  const _StatRow({
    required this.controller,
    required this.index,
    required this.label,
    required this.targetValue,
    required this.formatter,
    required this.ink,
    required this.muted,
  });

  final Animation<double> controller;
  final int index;
  final String label;
  final double? targetValue;
  final String Function(double) formatter;
  final Color ink;
  final Color muted;

  @override
  Widget build(BuildContext context) {
    final target = targetValue;
    final valueText = target == null
        ? Text(
            '–',
            style: TextStyle(
              fontFamily: AppFonts.body,
              fontWeight: FontWeight.w600,
              fontSize: 20,
              color: ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          )
        : AnimatedBuilder(
            animation: controller,
            builder: (context, _) {
              final startMs = _Entrance.statsStart + index * _Entrance.statStagger;
              final t = _stage(controller.value, startMs, startMs + _Entrance.statDuration, AppCurves.counter);
              return Text(
                formatter(target * t),
                style: TextStyle(
                  fontFamily: AppFonts.body,
                  fontWeight: FontWeight.w600,
                  fontSize: 20,
                  color: ink,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              );
            },
          );

    return Row(
      children: [
        valueText,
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
  const _WeekBars({required this.week, required this.ink, required this.controller, required this.repository});

  final List<({DateTime day, Night? night})> week;
  final Color ink;
  final Animation<double> controller;
  final NightRepository repository;

  static const _weekdayLabels = ['א', 'ב', 'ג', 'ד', 'ה', 'ו', 'ש'];

  @override
  Widget build(BuildContext context) {
    final minutesByDay = week.map((entry) => entry.night?.duration.inMinutes).toList();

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
        for (var i = 0; i < week.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.sm),
          _WeekBarRow(
            index: i,
            weekdayLabel: _weekdayLabels[week[i].day.weekday % 7],
            night: week[i].night,
            proportion: normalizeBarHeight(minutesByDay, i),
            isShortest: hasSpread && minutesByDay[i] != null && minutesByDay[i] == shortestMinutes,
            ink: ink,
            controller: controller,
            repository: repository,
          ),
        ],
      ],
    );
  }
}

/// A week-bar row whose bar grows from zero to [proportion] of the track
/// width, anchored at the track's right edge (the axis, next to the weekday
/// letter) and growing toward the left, staggered by [index] within the
/// entrance sequence. Its value label fades in shortly after the bar starts.
///
/// Rows for a night with data are tactile: a press scales the row down with
/// a light haptic, a 300ms long press opens that night directly, and a
/// plain tap flies the bar rectangle into the night screen's timeline band
/// via a shared [Hero] tag built from the night's (stable, database) id.
class _WeekBarRow extends StatefulWidget {
  const _WeekBarRow({
    required this.index,
    required this.weekdayLabel,
    required this.night,
    required this.proportion,
    required this.isShortest,
    required this.ink,
    required this.controller,
    required this.repository,
  });

  final int index;
  final String weekdayLabel;
  final Night? night;
  final double proportion;
  final bool isShortest;
  final Color ink;
  final Animation<double> controller;
  final NightRepository repository;

  @override
  State<_WeekBarRow> createState() => _WeekBarRowState();
}

class _WeekBarRowState extends State<_WeekBarRow> {
  static const _pressScale = 0.99;
  static const _pressDuration = Duration(milliseconds: 90);
  static const _longPressDuration = Duration(milliseconds: 300);

  bool _pressed = false;
  Timer? _longPressTimer;
  bool _longPressFired = false;

  String get _heroTag => 'night-bar-${widget.night!.id}';

  void _onTapDown(TapDownDetails details) {
    setState(() => _pressed = true);
    HapticFeedback.lightImpact();
    _longPressFired = false;
    _longPressTimer = Timer(_longPressDuration, _openDirect);
  }

  void _onTapUp(TapUpDetails details) {
    _longPressTimer?.cancel();
    if (mounted) setState(() => _pressed = false);
    if (!_longPressFired) _openWithHero();
  }

  void _onTapCancel() {
    _longPressTimer?.cancel();
    if (mounted) setState(() => _pressed = false);
  }

  void _openDirect() {
    _longPressFired = true;
    if (!mounted) return;
    setState(() => _pressed = false);
    Navigator.of(context).push(
      nightScreenRoute(context, night: widget.night!, repository: widget.repository),
    );
  }

  void _openWithHero() {
    Navigator.of(context).push(
      nightScreenRoute(context, night: widget.night!, repository: widget.repository, heroTag: _heroTag),
    );
  }

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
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
    final night = widget.night;
    final muted = widget.ink.withValues(alpha: 0.6);
    final barColor =
        widget.isShortest ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.secondary;
    final target = widget.proportion.clamp(0.0, 1.0);
    final value = night == null ? '–' : _formatHoursMinutes(night.duration);
    final barStart = _Entrance.weekBarsStart + widget.index * _Entrance.weekBarStagger;
    final labelStart = barStart + _Entrance.weekLabelDelay;

    final bar = night == null
        ? const SizedBox.shrink()
        : AnimatedBuilder(
            animation: widget.controller,
            builder: (context, _) {
              final barT = _stage(
                widget.controller.value,
                barStart,
                barStart + _Entrance.weekBarDuration,
                AppCurves.enter,
              );
              return _bar(target * barT, barColor);
            },
          );

    final row = SizedBox(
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
          Expanded(child: night == null ? bar : Hero(tag: _heroTag, child: bar)),
          SizedBox(
            width: 48,
            child: night == null
                ? Text(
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
                  )
                : AnimatedBuilder(
                    animation: widget.controller,
                    builder: (context, child) {
                      final labelT = _stage(
                        widget.controller.value,
                        labelStart,
                        labelStart + _Entrance.weekLabelDuration,
                        AppCurves.enter,
                      );
                      return Opacity(opacity: labelT, child: child);
                    },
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
          ),
        ],
      ),
    );

    if (night == null) return row;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: _onTapDown,
      onTapUp: _onTapUp,
      onTapCancel: _onTapCancel,
      child: AnimatedScale(
        scale: _pressed ? _pressScale : 1.0,
        duration: reduceMotion(context) ? Duration.zero : _pressDuration,
        curve: AppCurves.standard,
        child: row,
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
