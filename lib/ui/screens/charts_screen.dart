import 'package:flutter/material.dart';

import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';
import 'night_screen.dart';

enum _Range { week, month }

class ChartsScreen extends StatefulWidget {
  const ChartsScreen({super.key, required this.repository});

  final NightRepository repository;

  @override
  State<ChartsScreen> createState() => _ChartsScreenState();
}

class _ChartsScreenState extends State<ChartsScreen> {
  List<Night> _nights = const [];
  bool _loading = true;
  _Range _range = _Range.week;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final since = DateTime.now().subtract(const Duration(days: 29));
    final nights = await widget.repository.nightsSince(DateTime(since.year, since.month, since.day));
    if (mounted) {
      setState(() {
        _nights = nights;
        _loading = false;
      });
    }
  }

  List<Night> get _visibleNights {
    final days = _range == _Range.week ? 6 : 29;
    final cutoff = DateTime.now().subtract(Duration(days: days));
    final cutoffDate = DateTime(cutoff.year, cutoff.month, cutoff.day);
    return _nights.where((n) => !n.startUtc.toLocal().isBefore(cutoffDate)).toList()
      ..sort((a, b) => a.startUtc.compareTo(b.startUtc));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(AppStrings.chartsTitle)),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _nights.length < 2
                ? const _EmptyState()
                : _ChartsContent(
                    nights: _visibleNights,
                    range: _range,
                    repository: widget.repository,
                    onRangeChanged: (range) => setState(() => _range = range),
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
            Icon(Icons.show_chart_outlined, size: 40, color: muted),
            const SizedBox(height: AppSpacing.lg),
            Text(
              AppStrings.chartsPlaceholder,
              style: textTheme.bodyLarge?.copyWith(color: muted),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ChartsContent extends StatelessWidget {
  const _ChartsContent({
    required this.nights,
    required this.range,
    required this.repository,
    required this.onRangeChanged,
  });

  final List<Night> nights;
  final _Range range;
  final NightRepository repository;
  final ValueChanged<_Range> onRangeChanged;

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final totalMinutes = nights.fold<int>(0, (sum, n) => sum + n.duration.inMinutes);
    final averageMinutes = nights.isEmpty ? 0 : totalMinutes ~/ nights.length;
    final hours = averageMinutes ~/ 60;
    final minutes = averageMinutes % 60;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<_Range>(
            segments: const [
              ButtonSegment(value: _Range.week, label: Text(AppStrings.chartsRangeWeek)),
              ButtonSegment(value: _Range.month, label: Text(AppStrings.chartsRangeMonth)),
            ],
            selected: {range},
            onSelectionChanged: (selection) => onRangeChanged(selection.first),
          ),
          const SizedBox(height: AppSpacing.xxl),
          Text(AppStrings.chartsAverageDuration, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '$hours:${_twoDigits(minutes)}',
            style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 48),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.xxl),
          Text(AppStrings.chartsPerNight, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.lg),
          SizedBox(height: 190, child: _DurationBarChart(nights: nights, range: range, repository: repository)),
          const SizedBox(height: AppSpacing.xxl),
          Text(AppStrings.chartsBedtimeVsDuration, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.lg),
          _BedtimeDurationChart(nights: nights),
        ],
      ),
    );
  }
}

class _DurationBarChart extends StatelessWidget {
  const _DurationBarChart({required this.nights, required this.range, required this.repository});

  final List<Night> nights;
  final _Range range;
  final NightRepository repository;

  static const _weekdayLabels = ['א', 'ב', 'ג', 'ד', 'ה', 'ו', 'ש'];

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final barColor = Theme.of(context).brightness == Brightness.dark ? AppColorsDark.terracotta : AppColorsLight.terracotta;
    final gridColor = Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;

    final days = range == _Range.week ? 7 : 30;
    final today = DateTime.now();
    final dates = List.generate(
      days,
      (i) => DateTime(today.year, today.month, today.day).subtract(Duration(days: days - 1 - i)),
    );
    final nightsByDay = dates.map((day) {
      return nights.where((n) {
        final start = n.startUtc.toLocal();
        return start.year == day.year && start.month == day.month && start.day == day.day;
      }).firstOrNull;
    }).toList();
    final hoursByDay = nightsByDay.map((n) => n != null ? n.duration.inMinutes / 60 : null).toList();

    final maxHours = hoursByDay.whereType<double>().fold<double>(1, (max, h) => h > max ? h : max);

    return LayoutBuilder(
      builder: (context, constraints) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            const yAxisWidth = 26.0;
            final slotWidth = (constraints.maxWidth - yAxisWidth) / nightsByDay.length;
            final index = ((details.localPosition.dx - yAxisWidth) / slotWidth).floor().clamp(0, nightsByDay.length - 1);
            final night = nightsByDay[index];
            if (night == null) return;
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => NightScreen(night: night, repository: repository)),
            );
          },
          child: CustomPaint(
            size: Size(constraints.maxWidth, constraints.maxHeight),
            painter: _BarChartPainter(
              values: hoursByDay,
              maxValue: maxHours,
              barColor: barColor,
              gridColor: gridColor,
              labelStyle: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurface.withValues(alpha: 0.6)) ??
                  const TextStyle(),
              labelFor: range == _Range.week
                  ? (i) => _weekdayLabels[dates[i].weekday % 7]
                  : (i) => dates[i].day % 5 == 0 ? '${dates[i].day}' : '',
            ),
          ),
        );
      },
    );
  }
}

class _BarChartPainter extends CustomPainter {
  _BarChartPainter({
    required this.values,
    required this.maxValue,
    required this.barColor,
    required this.gridColor,
    required this.labelStyle,
    required this.labelFor,
  });

  final List<double?> values;
  final double maxValue;
  final Color barColor;
  final Color gridColor;
  final TextStyle labelStyle;
  final String Function(int index) labelFor;

  static String _formatHours(double hours) {
    final totalMinutes = (hours * 60).round();
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    return '$h:${m.toString().padLeft(2, '0')}';
  }

  @override
  void paint(Canvas canvas, Size size) {
    const valueLabelHeight = 14.0;
    const bottomLabelHeight = 16.0;
    const yAxisWidth = 26.0;

    final chartTop = valueLabelHeight;
    final chartBottom = size.height - bottomLabelHeight;
    final chartHeight = chartBottom - chartTop;
    final chartLeft = yAxisWidth;
    final chartWidth = size.width - chartLeft;

    var axisMax = maxValue <= 0 ? 1.0 : maxValue;
    var step = (axisMax / 4 * 2).ceilToDouble() / 2;
    if (step <= 0) step = 1;
    axisMax = step * 4;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;

    for (var tick = 0; tick <= 4; tick++) {
      final tickValue = step * tick;
      final y = chartBottom - (tickValue / axisMax) * chartHeight;
      canvas.drawLine(Offset(chartLeft, y), Offset(size.width, y), gridPaint);
      final label = tickValue == tickValue.roundToDouble() ? tickValue.round().toString() : tickValue.toStringAsFixed(1);
      final tickPainter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.right,
      )..layout(maxWidth: yAxisWidth - 4);
      tickPainter.paint(canvas, Offset(yAxisWidth - 4 - tickPainter.width, y - tickPainter.height / 2));
    }

    final slotWidth = chartWidth / values.length;
    final barWidth = (slotWidth * 0.5).clamp(2.0, 24.0);
    final barPaint = Paint()..color = barColor;

    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      final slotCenter = chartLeft + slotWidth * i + slotWidth / 2;
      if (value != null) {
        final barHeight = axisMax == 0 ? 0.0 : (value / axisMax) * chartHeight;
        final rect = Rect.fromLTWH(slotCenter - barWidth / 2, chartBottom - barHeight, barWidth, barHeight);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), barPaint);

        final valuePainter = TextPainter(
          text: TextSpan(text: _formatHours(value), style: labelStyle),
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.center,
        )..layout(maxWidth: slotWidth);
        final valueY = (chartBottom - barHeight - valuePainter.height - 2).clamp(0.0, chartBottom);
        valuePainter.paint(canvas, Offset(slotCenter - valuePainter.width / 2, valueY));
      }

      final label = labelFor(i);
      if (label.isNotEmpty) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: labelStyle),
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.center,
        )..layout(maxWidth: slotWidth);
        painter.paint(canvas, Offset(slotCenter - painter.width / 2, chartBottom + 2));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BarChartPainter oldDelegate) {
    return oldDelegate.values != values || oldDelegate.maxValue != maxValue || oldDelegate.barColor != barColor;
  }
}

class _BedtimeDurationChart extends StatelessWidget {
  const _BedtimeDurationChart({required this.nights});

  final List<Night> nights;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final dotColor = Theme.of(context).brightness == Brightness.dark ? AppColorsDark.pine : AppColorsLight.pine;
    final gridColor = Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;

    final points = nights.map((n) {
      final bedtime = n.startUtc.toLocal();
      // Hours after 18:00, wrapping past midnight, so a 20:00-08:00 range maps to 0-14.
      final hourOfEvening = (bedtime.hour - 18) % 24 + bedtime.minute / 60;
      return _ScatterPoint(x: hourOfEvening, y: n.duration.inMinutes / 60);
    }).toList();

    final averageX = points.isEmpty ? null : points.fold<double>(0, (sum, p) => sum + p.x) / points.length;
    final labelStyle = Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurface.withValues(alpha: 0.6)) ??
        const TextStyle();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 180,
          child: LayoutBuilder(
            builder: (context, constraints) {
              return CustomPaint(
                size: Size(constraints.maxWidth, constraints.maxHeight),
                painter: _ScatterChartPainter(
                  points: points,
                  averageX: averageX,
                  dotColor: dotColor,
                  gridColor: gridColor,
                  labelStyle: labelStyle,
                ),
              );
            },
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(AppStrings.chartsBedtimeCaption, style: labelStyle, textAlign: TextAlign.center),
      ],
    );
  }
}

class _ScatterPoint {
  const _ScatterPoint({required this.x, required this.y});

  final double x;
  final double y;
}

class _ScatterChartPainter extends CustomPainter {
  _ScatterChartPainter({
    required this.points,
    required this.averageX,
    required this.dotColor,
    required this.gridColor,
    required this.labelStyle,
  });

  final List<_ScatterPoint> points;
  final double? averageX;
  final Color dotColor;
  final Color gridColor;
  final TextStyle labelStyle;

  static const _maxX = 14.0; // 18:00 through 08:00 the next day.

  @override
  void paint(Canvas canvas, Size size) {
    const bottomLabelHeight = 18.0;
    const yAxisWidth = 30.0;
    final chartHeight = size.height - bottomLabelHeight;
    final chartLeft = yAxisWidth;
    final chartWidth = size.width - chartLeft;

    var maxY = points.map((p) => p.y).fold<double>(1, (max, y) => y > max ? y : max);
    var yStep = (maxY / 4 * 2).ceilToDouble() / 2;
    if (yStep <= 0) yStep = 1;
    maxY = yStep * 4;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    canvas.drawLine(Offset(chartLeft, 0), Offset(chartLeft, chartHeight), gridPaint);
    canvas.drawLine(Offset(chartLeft, chartHeight), Offset(size.width, chartHeight), gridPaint);

    for (var tick = 0; tick <= 4; tick++) {
      final tickValue = yStep * tick;
      final y = chartHeight - (tickValue / maxY) * chartHeight;
      final label = tickValue == tickValue.roundToDouble() ? tickValue.round().toString() : tickValue.toStringAsFixed(1);
      final tickPainter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.right,
      )..layout(maxWidth: yAxisWidth - 4);
      tickPainter.paint(canvas, Offset(yAxisWidth - 4 - tickPainter.width, y - tickPainter.height / 2));
    }

    if (averageX != null) {
      final dashPaint = Paint()
        ..color = dotColor.withValues(alpha: 0.6)
        ..strokeWidth = 1.5;
      final x = chartLeft + (averageX!.clamp(0, _maxX) / _maxX) * chartWidth;
      const dashHeight = 4.0;
      const gap = 3.0;
      var y = 0.0;
      while (y < chartHeight) {
        canvas.drawLine(Offset(x, y), Offset(x, (y + dashHeight).clamp(0, chartHeight)), dashPaint);
        y += dashHeight + gap;
      }
    }

    final dotPaint = Paint()..color = dotColor;
    for (final point in points) {
      final dx = chartLeft + (point.x.clamp(0, _maxX) / _maxX) * chartWidth;
      final dy = chartHeight - (point.y / maxY) * chartHeight;
      canvas.drawCircle(Offset(dx, dy), 4, dotPaint);
    }

    for (final hourLabel in const [20, 0, 4, 8]) {
      final x = chartLeft + (((hourLabel - 18) % 24) / _maxX) * chartWidth;
      final text = '${hourLabel.toString().padLeft(2, '0')}:00';
      final painter = TextPainter(
        text: TextSpan(text: text, style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, Offset((x - painter.width / 2).clamp(chartLeft, size.width - painter.width), chartHeight + 2));
    }
  }

  @override
  bool shouldRepaint(covariant _ScatterChartPainter oldDelegate) {
    return oldDelegate.points != points || oldDelegate.averageX != averageX || oldDelegate.dotColor != dotColor;
  }
}
