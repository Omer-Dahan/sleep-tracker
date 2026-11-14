import 'package:flutter/material.dart';

import '../../data/demo_seed.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';
import 'night_screen.dart';

class TodayScreen extends StatefulWidget {
  const TodayScreen({super.key, required this.repository});

  final NightRepository repository;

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
                ? const _EmptyState()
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

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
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
          _LastNightCard(night: night, segments: segments, repository: repository),
          const SizedBox(height: AppSpacing.sm),
          Text(
            AppStrings.todayDragHint,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                ),
          ),
        ],
      ),
    );
  }
}

class _LastNightCard extends StatelessWidget {
  const _LastNightCard({required this.night, required this.segments, required this.repository});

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
    final isSplit = segments.length > 1;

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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(AppStrings.todayLastNightTitle, style: textTheme.titleMedium),
                Text(_formatHoursMinutes(night.duration), style: textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '${_formatTime(night.startUtc)} עד ${_formatTime(night.endUtc)} · ${_awakeningsLabel(night.awakenings)}',
              style: textTheme.bodyMedium?.copyWith(color: muted),
            ),
            if (isSplit) ...[
              const SizedBox(height: AppSpacing.sm),
              for (final segment in segments)
                Text(
                  '${_formatTime(segment.startUtc)} עד ${_formatTime(segment.endUtc)}',
                  style: textTheme.bodySmall?.copyWith(color: muted),
                ),
            ],
          ],
        ),
      ),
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
