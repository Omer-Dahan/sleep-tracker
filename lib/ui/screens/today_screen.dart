import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/reminder_planner.dart';
import '../../core/scan_clock.dart';
import '../../core/usage_source.dart';
import '../../data/demo_seed.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';
import 'night_screen.dart';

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

  @override
  void initState() {
    super.initState();
    _load();
    _loadReminderStatus();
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
    await widget.repository.syncFromUsageSource(widget.usageSource);
    await ScanClock.record();
    final night = await widget.repository.latestNight();
    if (!mounted) return;
    setState(() => _scanning = false);
    await _loadLastScan();
    if (!mounted) return;
    if (night == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(AppStrings.todayRescanNoWindowFound)),
      );
    } else {
      widget.onRescanned();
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

class _TodayContent extends StatelessWidget {
  const _TodayContent({
    required this.night,
    required this.week,
    required this.segments,
    required this.repository,
    required this.reminderEnabled,
    required this.reminderTimeLabel,
    required this.onOpenSettings,
  });

  final Night night;
  final List<Night> week;
  final List<NightSegment> segments;
  final NightRepository repository;
  final bool reminderEnabled;
  final String? reminderTimeLabel;
  final VoidCallback? onOpenSettings;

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
          Text(
            _formatHoursMinutes(duration),
            style: Theme.of(context).textTheme.displayLarge?.copyWith(
                  fontSize: 60,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(summaryLine, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: AppSpacing.xxl),
          _WeekStrip(nights: week),
          const SizedBox(height: AppSpacing.xxl),
          _NightOpenRow(night: night, segments: segments, repository: repository),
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
        ],
      ),
    );
  }
}

class _NightOpenRow extends StatelessWidget {
  const _NightOpenRow({required this.night, required this.segments, required this.repository});

  final Night night;
  final List<NightSegment> segments;
  final NightRepository repository;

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

    return InkWell(
      borderRadius: BorderRadius.circular(AppRadii.card),
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => NightScreen(night: night, repository: repository),
          ),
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
    );
  }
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

    String avgBedtime = '–';
    String avgDuration = '–';
    String avgAwakenings = '–';
    if (week.isNotEmpty) {
      final bedtimeMinutes = week.map((n) {
        final local = n.startUtc.toLocal();
        return local.hour * 60 + local.minute;
      }).reduce((a, b) => a + b) / week.length;
      final bedtime = Duration(minutes: bedtimeMinutes.round());
      avgBedtime = '${_twoDigits(bedtime.inHours)}:${_twoDigits(bedtime.inMinutes.remainder(60))}';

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
          if (reminderEnabled && reminderTimeLabel != null) ...[
            Row(
              children: [
                Icon(Icons.notifications_outlined, size: 18, color: muted),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: Text(reminderTimeLabel!, style: textTheme.bodyMedium?.copyWith(color: muted))),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
          ] else ...[
            InkWell(
              onTap: onOpenSettings,
              child: Row(
                children: [
                  Icon(Icons.notifications_off_outlined, size: 18, color: muted),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(AppStrings.todayReminderOff, style: textTheme.bodyMedium?.copyWith(color: muted)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          Row(
            children: [
              Expanded(child: _StatColumn(label: AppStrings.todayAvgBedtime, value: avgBedtime)),
              Expanded(child: _StatColumn(label: AppStrings.todayAvgDuration, value: avgDuration)),
              Expanded(child: _StatColumn(label: AppStrings.todayAvgAwakenings, value: avgAwakenings)),
            ],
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

    return Row(
      children: days.map((day) {
        final night = nights.where((n) {
          final start = n.startUtc.toLocal();
          return start.year == day.year && start.month == day.month && start.day == day.day;
        }).firstOrNull;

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
