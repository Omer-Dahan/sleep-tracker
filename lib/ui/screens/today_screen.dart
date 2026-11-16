import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app.dart';
import '../../core/health_card_selection.dart';
import '../../core/reminder_planner.dart';
import '../../core/scan_clock.dart';
import '../../core/usage_source.dart';
import '../../data/demo_seed.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/motion.dart';
import '../theme/tokens.dart';
import '../widgets/health_cards_section.dart';
import '../widgets/press_scale.dart';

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
  bool _reminderEnabled = false;
  String? _reminderTimeLabel;
  bool _sensorCorroborationEnabled = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadReminderStatus();
    _loadSensorCorroborationStatus();
  }

  Future<void> _loadSensorCorroborationStatus() async {
    final enabled = await widget.repository.isSensorCorroborationEnabled();
    if (mounted) setState(() => _sensorCorroborationEnabled = enabled);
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

  Future<void> _loadReminderStatus() async {
    final prefs = await SharedPreferences.getInstance();
    final notifications = FlutterLocalNotificationsPlugin();
    final planner = ReminderPlanner(
      nightRepository: widget.repository,
      notifications: notifications,
      prefs: prefs,
    );
    final enabled = planner.eveningEnabled;
    final timeLabel = enabled ? await planner.eveningReminderTimeLabel() : null;
    if (mounted) {
      setState(() {
        _reminderEnabled = enabled;
        _reminderTimeLabel = timeLabel;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(AppStrings.todayTitle),
        actions: kSeedDemo
            ? [
                const Padding(
                  padding: EdgeInsets.only(left: AppSpacing.lg),
                  child: Chip(
                    label: Text('נתוני הדגמה'),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ]
            : null,
      ),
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
                    reminderEnabled: _reminderEnabled,
                    reminderTimeLabel: _reminderTimeLabel,
                    onOpenSettings: widget.onOpenSettings,
                    sensorCorroborationEnabled: _sensorCorroborationEnabled,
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

String _segmentsLabel(int count) {
  return count <= 1 ? AppStrings.todaySegmentOne : '$count קטעי שינה';
}

/// Maps night [index]'s sleep duration (in minutes, within [minutesByDay])
/// onto a 0..1 bar-height proportion, scaled between the week's shortest and
/// longest night. [floor] is the minimum proportion a present night draws,
/// so the shortest night in a week with real spread still shows a visible
/// bar. A missing night (`null`) draws nothing, and a week with no spread at
/// all (a single night, or every present night the same length) draws every
/// present night at full height, since there is nothing to contrast.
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

class _TodayContent extends StatelessWidget {
  const _TodayContent({
    required this.night,
    required this.week,
    required this.segments,
    required this.repository,
    required this.reminderEnabled,
    required this.reminderTimeLabel,
    required this.onOpenSettings,
    required this.sensorCorroborationEnabled,
  });

  final Night night;
  final List<Night> week;
  final List<NightSegment> segments;
  final NightRepository repository;
  final bool reminderEnabled;
  final String? reminderTimeLabel;
  final VoidCallback? onOpenSettings;
  final bool sensorCorroborationEnabled;

  @override
  Widget build(BuildContext context) {
    final duration = night.duration;
    final summaryLine =
        '${_formatTime(night.startUtc)} עד ${_formatTime(night.endUtc)} · ${_awakeningsLabel(night.awakenings)}';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(AppStrings.todaySleepDuration, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: duration.inMinutes.toDouble()),
            duration: reduceMotion(context) ? Duration.zero : AppDurations.counter,
            curve: AppCurves.counter,
            builder: (context, minutes, _) => Text(
              _formatHoursMinutes(Duration(minutes: minutes.round())),
              style: Theme.of(context).textTheme.displayLarge?.copyWith(
                    fontSize: 60,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(summaryLine, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: AppSpacing.xxl),
          _WeekStrip(nights: week),
          const SizedBox(height: AppSpacing.xxl),
          _FadeSlideIn(
            delay: Duration.zero,
            child: _NightOpenRow(
              night: night,
              segments: segments,
              repository: repository,
              sensorCorroborationEnabled: sensorCorroborationEnabled,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            AppStrings.todayDragHint,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                ),
          ),
          const SizedBox(height: AppSpacing.xxl),
          _WeekSummaryCard(
            week: week,
            reminderEnabled: reminderEnabled,
            reminderTimeLabel: reminderTimeLabel,
            onOpenSettings: onOpenSettings,
          ),
          const SizedBox(height: AppSpacing.xxl),
          _FadeSlideIn(
            delay: const Duration(milliseconds: 120),
            child: HealthCardsSection(night: night, week: week),
          ),
        ],
      ),
    );
  }
}

class _NightOpenRow extends StatelessWidget {
  const _NightOpenRow({
    required this.night,
    required this.segments,
    required this.repository,
    required this.sensorCorroborationEnabled,
  });

  final Night night;
  final List<NightSegment> segments;
  final NightRepository repository;
  final bool sensorCorroborationEnabled;

  @override
  Widget build(BuildContext context) {
    final cardBorder = Theme.of(context).brightness == Brightness.dark
        ? AppColorsDark.cardBorder
        : AppColorsLight.cardBorder;
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final subtitle = night.corrected
        ? '${_segmentsLabel(segments.length)} · ${AppStrings.todayCorrected}'
        : _segmentsLabel(segments.length);

    return PressScale(
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.card),
        onTap: () {
          Navigator.of(context).push(
            nightScreenRoute(context, night: night, repository: repository),
          );
        },
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.lg),
          decoration: BoxDecoration(
            border: Border.all(color: cardBorder, width: 1),
            borderRadius: BorderRadius.circular(AppRadii.card),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(AppStrings.todayLastNightTitle, style: textTheme.titleMedium),
                    const SizedBox(height: AppSpacing.xs),
                    Text(subtitle, style: textTheme.bodyMedium?.copyWith(color: muted)),
                    if (sensorCorroborationEnabled) ...[
                      const SizedBox(height: AppSpacing.sm),
                      _CorroborationBadge(night: night),
                    ],
                  ],
                ),
              ),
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

/// Where a night's sensor-corroboration numbers (as stored on [Night] by
/// [NightRepository.applyCorroboration]) land for badge purposes: a night
/// never checked, or checked but with too little overlap and too low
/// confidence to call either way, reads the same as "no data" so the badge
/// never claims more than it knows.
enum _CorroborationStatus { supported, conflict, noData }

_CorroborationStatus _corroborationStatusOf(Night night) {
  if (night.sensorSupported == true) return _CorroborationStatus.supported;
  if (night.sensorConflict == true) return _CorroborationStatus.conflict;
  return _CorroborationStatus.noData;
}

/// Small badge on the tonight card showing whether sensor data backs up,
/// contradicts, or simply doesn't cover this night. Tapping it opens a sheet
/// with both the usage-derived duration and the sensor-derived number behind
/// the badge.
class _CorroborationBadge extends StatelessWidget {
  const _CorroborationBadge({required this.night});

  final Night night;

  @override
  Widget build(BuildContext context) {
    final status = _corroborationStatusOf(night);
    final colorScheme = Theme.of(context).colorScheme;
    final (label, icon, color) = switch (status) {
      _CorroborationStatus.supported => (
          AppStrings.todaySensorSupported,
          Icons.verified_outlined,
          colorScheme.secondary,
        ),
      _CorroborationStatus.conflict => (
          AppStrings.todaySensorConflict,
          Icons.error_outline,
          colorScheme.error,
        ),
      _CorroborationStatus.noData => (
          AppStrings.todaySensorNoData,
          Icons.help_outline,
          colorScheme.onSurface.withValues(alpha: 0.6),
        ),
    };

    return PressScale(
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.card),
        onTap: () => _showCorroborationSheet(context, night, status),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
          decoration: BoxDecoration(
            border: Border.all(color: color.withValues(alpha: 0.4)),
            borderRadius: BorderRadius.circular(AppRadii.card),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: AppSpacing.xs),
              Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color)),
            ],
          ),
        ),
      ),
    );
  }
}

void _showCorroborationSheet(BuildContext context, Night night, _CorroborationStatus status) {
  final confidencePercent =
      night.sensorConfidence == null ? null : (night.sensorConfidence! * 100).round();
  final explanation = switch (status) {
    _CorroborationStatus.supported => AppStrings.todaySensorSheetSupported,
    _CorroborationStatus.conflict => AppStrings.todaySensorSheetConflict,
    _CorroborationStatus.noData => AppStrings.todaySensorSheetNoData,
  };

  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      final muted = Theme.of(sheetContext).colorScheme.onSurface.withValues(alpha: 0.6);
      return Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.xl, AppSpacing.sm, AppSpacing.xl, AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(AppStrings.todaySensorSheetTitle, style: Theme.of(sheetContext).textTheme.titleMedium),
            const SizedBox(height: AppSpacing.md),
            Text(explanation, style: Theme.of(sheetContext).textTheme.bodyMedium),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '${AppStrings.todaySensorSheetUsageDuration} ${_formatHoursMinutes(night.duration)}',
              style: Theme.of(sheetContext).textTheme.bodyMedium?.copyWith(color: muted),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              confidencePercent == null
                  ? '${AppStrings.todaySensorSheetSensorMatch} –'
                  : '${AppStrings.todaySensorSheetSensorMatch} $confidencePercent%',
              style: Theme.of(sheetContext).textTheme.bodyMedium?.copyWith(color: muted),
            ),
          ],
        ),
      );
    },
  );
}

class _WeekSummaryCard extends StatelessWidget {
  const _WeekSummaryCard({
    required this.week,
    required this.reminderEnabled,
    required this.reminderTimeLabel,
    required this.onOpenSettings,
  });

  final List<Night> week;
  final bool reminderEnabled;
  final String? reminderTimeLabel;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final cardBorder = Theme.of(context).brightness == Brightness.dark
        ? AppColorsDark.cardBorder
        : AppColorsLight.cardBorder;
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);

    final avgBedtime = averageBedtimeLabel(week);
    String avgDuration = '–';
    String avgAwakenings = '–';
    if (week.isNotEmpty) {
      final durationMinutes =
          week.map((n) => n.duration.inMinutes).reduce((a, b) => a + b) / week.length;
      avgDuration = _formatHoursMinutes(Duration(minutes: durationMinutes.round()));

      final awakenings = week.map((n) => n.awakenings).reduce((a, b) => a + b) / week.length;
      avgAwakenings = awakenings == awakenings.roundToDouble()
          ? awakenings.toStringAsFixed(0)
          : awakenings.toStringAsFixed(1);
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        border: Border.all(color: cardBorder, width: 1),
        borderRadius: BorderRadius.circular(AppRadii.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AppStrings.todayWeekTitle, style: textTheme.titleMedium),
          const SizedBox(height: AppSpacing.md),
          _FadeSlideIn(
            delay: const Duration(milliseconds: 40),
            child: reminderEnabled && reminderTimeLabel != null
                ? Row(
                    children: [
                      Icon(Icons.notifications_outlined, size: 18, color: muted),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(child: Text(reminderTimeLabel!, style: textTheme.bodyMedium?.copyWith(color: muted))),
                    ],
                  )
                : PressScale(
                    child: InkWell(
                      onTap: onOpenSettings,
                      child: Row(
                        children: [
                          Icon(Icons.notifications_off_outlined, size: 18, color: muted),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child:
                                Text(AppStrings.todayReminderOff, style: textTheme.bodyMedium?.copyWith(color: muted)),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: AppSpacing.md),
          _FadeSlideIn(
            delay: const Duration(milliseconds: 80),
            child: Row(
              children: [
                Expanded(child: _StatColumn(label: AppStrings.todayAvgBedtime, value: avgBedtime)),
                Expanded(child: _StatColumn(label: AppStrings.todayAvgDuration, value: avgDuration)),
                Expanded(child: _StatColumn(label: AppStrings.todayAvgAwakenings, value: avgAwakenings)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatColumn extends StatelessWidget {
  const _StatColumn({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    return Column(
      children: [
        Text(value, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpacing.xs),
        Text(
          label,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: muted),
        ),
      ],
    );
  }
}

class _WeekStrip extends StatelessWidget {
  const _WeekStrip({required this.nights});

  final List<Night> nights;

  static const _weekdayLabels = ['א', 'ב', 'ג', 'ד', 'ה', 'ו', 'ש'];

  @override
  Widget build(BuildContext context) {
    final cardBorder = Theme.of(context).brightness == Brightness.dark
        ? AppColorsDark.cardBorder
        : AppColorsLight.cardBorder;
    final today = DateTime.now();
    final days = List.generate(7, (i) => DateTime(today.year, today.month, today.day).subtract(Duration(days: 6 - i)));
    const barMaxHeight = 32.0;
    final nightsByDay = days.map((day) {
      return nights.where((n) {
        final start = n.startUtc.toLocal();
        return start.year == day.year && start.month == day.month && start.day == day.day;
      }).firstOrNull;
    }).toList();
    final minutesByDay = nightsByDay.map((n) => n?.duration.inMinutes).toList();

    return Row(
      children: days.asMap().entries.map((entry) {
        final index = entry.key;
        final day = entry.value;
        final night = nightsByDay[index];
        final proportion = normalizeBarHeight(minutesByDay, index);

        return Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs / 2),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              decoration: BoxDecoration(
                border: Border.all(color: cardBorder, width: 1),
                borderRadius: BorderRadius.circular(AppRadii.card),
              ),
              child: Column(
                children: [
                  Text(_weekdayLabels[day.weekday % 7], style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: AppSpacing.sm),
                  _WeekCellBar(index: index, targetHeight: proportion * barMaxHeight, maxHeight: barMaxHeight),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    night != null ? _formatHoursMinutes(night.duration) : '–',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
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

/// A week-strip bar that grows from zero height to [targetHeight], after a
/// stagger of 30ms per [index]. Appears at full height instantly under reduced motion.
class _WeekCellBar extends StatefulWidget {
  const _WeekCellBar({required this.index, required this.targetHeight, required this.maxHeight});

  final int index;
  final double targetHeight;
  final double maxHeight;

  @override
  State<_WeekCellBar> createState() => _WeekCellBarState();
}

class _WeekCellBarState extends State<_WeekCellBar> {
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

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary.withValues(alpha: 0.5);
    final reduced = reduceMotion(context);
    final height = reduced ? widget.targetHeight : null;
    return SizedBox(
      height: widget.maxHeight,
      width: 6,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: height != null
            ? _bar(height, color)
            : TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: _started ? widget.targetHeight : 0),
                duration: AppDurations.slow,
                curve: AppCurves.enter,
                builder: (context, h, _) => _bar(h, color),
              ),
      ),
    );
  }

  Widget _bar(double height, Color color) {
    return Container(
      height: height,
      width: 6,
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
    );
  }
}
