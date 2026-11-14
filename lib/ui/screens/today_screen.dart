import 'package:flutter/material.dart';

import '../../data/night_repository.dart';
import '../strings.dart';

class TodayScreen extends StatefulWidget {
  const TodayScreen({super.key, required this.repository});

  final NightRepository repository;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  Night? _night;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final night = await widget.repository.latestNight();
    if (mounted) {
      setState(() {
        _night = night;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(AppStrings.todayTitle)),
      body: Center(
        child: _loading
            ? const CircularProgressIndicator()
            : _night == null
                ? const Text(AppStrings.todayPlaceholder)
                : _NightSummary(night: _night!),
      ),
    );
  }
}

class _NightSummary extends StatelessWidget {
  const _NightSummary({required this.night});

  final Night night;

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  static String _time(DateTime utc) {
    final local = utc.toLocal();
    return '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}';
  }

  static String _duration(Duration duration) {
    return '${duration.inHours} שעות ו-${duration.inMinutes.remainder(60)} דקות';
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(AppStrings.todaySleepDuration, style: textTheme.titleMedium),
          Text(_duration(night.duration), style: textTheme.headlineMedium),
          const SizedBox(height: 24),
          _StatRow(label: AppStrings.todayBedtime, value: _time(night.startUtc)),
          _StatRow(label: AppStrings.todayWakeTime, value: _time(night.endUtc)),
          _StatRow(label: AppStrings.todayAwakenings, value: '${night.awakenings}'),
        ],
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyLarge),
          Text(value, style: Theme.of(context).textTheme.bodyLarge),
        ],
      ),
    );
  }
}
