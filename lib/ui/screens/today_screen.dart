import 'package:flutter/material.dart';

import '../../data/demo_seed.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';

class TodayScreen extends StatefulWidget {
  const TodayScreen({super.key, required this.repository});

  final NightRepository repository;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  Night? _night;
  List<Night> _week = const [];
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
    if (mounted) {
      setState(() {
        _night = night;
        _week = week;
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
                : _TodayContent(night: _night!, week: _week),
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

class _TodayContent extends StatelessWidget {
  const _TodayContent({required this.night, required this.week});

  final Night night;
  final List<Night> week;

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  static String _time(DateTime utc) {
    final local = utc.toLocal();
    return '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}';
  }

  static String _awakeningsLabel(int count) {
    return count == 1 ? 'התעוררות אחת' : '$count התעוררויות';
  }

  @override
  Widget build(BuildContext context) {
    final duration = night.duration;
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final summaryLine =
        '${_time(night.startUtc)} עד ${_time(night.endUtc)} · ${_awakeningsLabel(night.awakenings)}';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(AppStrings.todaySleepDuration, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '$hours:${_twoDigits(minutes)}',
            style: Theme.of(context).textTheme.displayLarge?.copyWith(
                  fontSize: 60,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(summaryLine, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: AppSpacing.xxl),
          _WeekStrip(nights: week),
        ],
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
        final hours = night != null ? night.duration.inMinutes / 60 : null;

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
                    hours != null ? hours.toStringAsFixed(1) : '–',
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
