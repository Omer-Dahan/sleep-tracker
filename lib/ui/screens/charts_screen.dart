import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/nap.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/motion.dart';
import '../theme/tokens.dart';
import 'nap_screen.dart';

enum _Range { week, month }

class ChartsScreen extends StatefulWidget {
  const ChartsScreen({super.key, required this.repository, this.napRepository});

  final NightRepository repository;
  final NapRepository? napRepository;

  @override
  State<ChartsScreen> createState() => _ChartsScreenState();
}

class _ChartsScreenState extends State<ChartsScreen> {
  late final NapRepository _napRepository = widget.napRepository ?? InMemoryNapRepository();

  List<Night> _nights = const [];
  List<Nap> _naps = const [];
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
    final naps = await _napRepository.recentNaps(limit: 400);
    if (mounted) {
      setState(() {
        _nights = nights;
        _naps = naps;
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

  List<Nap> get _visibleNaps {
    final days = _range == _Range.week ? 6 : 29;
    final cutoff = DateTime.now().subtract(Duration(days: days));
    final cutoffDate = DateTime(cutoff.year, cutoff.month, cutoff.day);
    return _naps.where((n) => !n.startUtc.toLocal().isBefore(cutoffDate)).toList();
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
                    naps: _visibleNaps,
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

/// The short terracotta bar's height (in logical px, between [minHeight] and
/// [maxHeight]) for a nap lasting [minutes], scaled linearly up to
/// [capMinutes] so a long nap doesn't dwarf the chart it sits under.
double napBarHeightFor(int minutes, {double minHeight = 2.0, double maxHeight = 6.0, double capMinutes = 90.0}) {
  final clamped = minutes.clamp(0, capMinutes.round()).toDouble();
  return minHeight + (maxHeight - minHeight) * (clamped / capMinutes);
}

/// The paint alpha for a nap bar: full for a completed (or running) nap,
/// dimmed for one that was cancelled before it rang.
double napOpacityFor(NapStatus status) => status == NapStatus.cancelled ? 0.45 : 1.0;

/// [local]'s position on the shared bedtime/nap hour axis: hours after
/// 18:00, wrapping past midnight, so a time between 18:00 and 08:00 the next
/// day maps to 0..14. Shared by the bedtime-vs-duration scatter chart and by
/// nap markers on that same axis.
double hourOfEveningFor(DateTime local) => (local.hour - 18) % 24 + local.minute / 60;

class _NapLegendItem extends StatelessWidget {
  const _NapLegendItem();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: AppSpacing.xs),
        Text(AppStrings.chartsNapLegend, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: muted)),
      ],
    );
  }
}

class _ChartsContent extends StatelessWidget {
  const _ChartsContent({
    required this.nights,
    required this.naps,
    required this.range,
    required this.repository,
    required this.onRangeChanged,
  });

  final List<Night> nights;
  final List<Nap> naps;
  final _Range range;
  final NightRepository repository;
  final ValueChanged<_Range> onRangeChanged;

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final sparse = nights.length < 2;
    final totalMinutes = nights.fold<int>(0, (sum, n) => sum + n.duration.inMinutes);
    final averageMinutes = sparse ? 0 : totalMinutes ~/ nights.length;
    final hours = averageMinutes ~/ 60;
    final minutes = averageMinutes % 60;

    // Matches the Material 3 NavigationBar default height in app.dart, so the
    // scatter caption clears the bottom nav bar with extra breathing room.
    const navigationBarHeight = 80.0;
    // Section gap shrunk from AppSpacing.xxl (28) to 20 so the whole column
    // fits a short screen without scrolling. Block budget, 3 gaps between
    // the 4 sections:
    //   segmentedControl 48 + gap 20 + averageBlock 120 + gap 20
    //   + durationChart 220 + gap 20 + bedtimeChart 240 = 688
    // Plus top padding (AppSpacing.xl = 20) and bottom padding
    // (navigationBarHeight 80 + 24 = 104): 688 + 20 + 104 = 812 total.
    // For a 2400px-tall phone (screenHeight) with a 24px status bar and a
    // 48px system navigation bar: 2400 - 24 - 48 - 32 = 2296, comfortably
    // above the 812 the column actually needs, so SingleChildScrollView
    // below is a fallback for unusually short/zoomed viewports, not the
    // normal path.
    const sectionGap = 20.0;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xl,
        navigationBarHeight + 24,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 48,
            child: SegmentedButton<_Range>(
              segments: const [
                ButtonSegment(value: _Range.week, label: Text(AppStrings.chartsRangeWeek)),
                ButtonSegment(value: _Range.month, label: Text(AppStrings.chartsRangeMonth)),
              ],
              selected: {range},
              onSelectionChanged: (selection) => onRangeChanged(selection.first),
            ),
          ),
          const SizedBox(height: sectionGap),
          if (sparse)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
              child: Text(
                AppStrings.chartsRangeSparse,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                textAlign: TextAlign.center,
              ),
            )
          else ...[
            SizedBox(
              height: 120,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(AppStrings.chartsAverageDuration, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '$hours:${_twoDigits(minutes)}',
                    style: Theme.of(context).textTheme.displayLarge?.copyWith(fontSize: 48),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
            const SizedBox(height: sectionGap),
            SizedBox(
              height: 220,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(AppStrings.chartsPerNight, style: Theme.of(context).textTheme.titleMedium)),
                      if (naps.isNotEmpty) const _NapLegendItem(),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Expanded(child: _DurationBarChart(nights: nights, naps: naps, range: range, repository: repository)),
                ],
              ),
            ),
            const SizedBox(height: sectionGap),
            SizedBox(
              height: 240,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(AppStrings.chartsBedtimeVsDuration, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: AppSpacing.sm),
                  Expanded(child: _BedtimeDurationChart(nights: nights, naps: naps)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DurationBarChart extends StatefulWidget {
  const _DurationBarChart({required this.nights, required this.naps, required this.range, required this.repository});

  final List<Night> nights;
  final List<Nap> naps;
  final _Range range;
  final NightRepository repository;

  static const _weekdayLabels = ['א', 'ב', 'ג', 'ד', 'ה', 'ו', 'ש'];
  static const _barStagger = Duration(milliseconds: 30);
  static const _staggerBarLimit = 14;

  @override
  State<_DurationBarChart> createState() => _DurationBarChartState();
}

class _DurationBarChartState extends State<_DurationBarChart> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  bool _didStartInitialAnimation = false;

  int get _barCount => widget.range == _Range.week ? 7 : 30;

  bool get _grouped => _barCount > _DurationBarChart._staggerBarLimit;

  Duration _totalDuration() {
    if (_grouped) return AppDurations.route;
    return AppDurations.route + _DurationBarChart._barStagger * (_barCount - 1);
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _totalDuration());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // MediaQuery isn't available yet in initState, so the first start happens here instead.
    if (_didStartInitialAnimation) return;
    _didStartInitialAnimation = true;
    if (reduceMotion(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(_DurationBarChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.range != widget.range || oldWidget.nights != widget.nights) {
      _controller.duration = _totalDuration();
      if (reduceMotion(context)) {
        _controller.value = 1;
      } else {
        _controller.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _progressFor(int index) {
    if (_grouped) return AppCurves.enter.transform(_controller.value);
    final totalMs = _totalDuration().inMilliseconds.toDouble();
    final startMs = _DurationBarChart._barStagger.inMilliseconds * index;
    final endMs = startMs + AppDurations.route.inMilliseconds;
    final elapsedMs = _controller.value * totalMs;
    final t = ((elapsedMs - startMs) / (endMs - startMs)).clamp(0.0, 1.0);
    return AppCurves.enter.transform(t);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final barColor = Theme.of(context).colorScheme.primary;
    final gridColor = Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;

    final days = widget.range == _Range.week ? 7 : 30;
    final today = DateTime.now();
    final dates = List.generate(
      days,
      (i) => DateTime(today.year, today.month, today.day).subtract(Duration(days: days - 1 - i)),
    );
    final nightsByDay = dates.map((day) {
      return widget.nights.where((n) {
        final start = n.startUtc.toLocal();
        return start.year == day.year && start.month == day.month && start.day == day.day;
      }).firstOrNull;
    }).toList();
    final hoursByDay = nightsByDay.map((n) => n != null ? n.duration.inMinutes / 60 : null).toList();

    final napsByDay = dates.map((day) {
      Nap? longest;
      for (final nap in widget.naps) {
        final start = nap.startUtc.toLocal();
        if (start.year != day.year || start.month != day.month || start.day != day.day) continue;
        if (longest == null || nap.duration > longest.duration) longest = nap;
      }
      return longest;
    }).toList();

    final maxHours = hoursByDay.whereType<double>().fold<double>(1, (max, h) => h > max ? h : max);
    final reduced = reduceMotion(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            const yAxisWidth = 28.0;
            final slotWidth = (constraints.maxWidth - yAxisWidth) / nightsByDay.length;
            final index = (details.localPosition.dx / slotWidth).floor().clamp(0, nightsByDay.length - 1);
            final night = nightsByDay[index];
            if (night == null) return;
            Navigator.of(context).push(
              nightScreenRoute(context, night: night, repository: widget.repository),
            );
          },
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final progress = reduced
                  ? List.filled(hoursByDay.length, 1.0)
                  : List.generate(hoursByDay.length, _progressFor);
              return RepaintBoundary(
                child: CustomPaint(
                  size: Size(constraints.maxWidth, constraints.maxHeight),
                  painter: _BarChartPainter(
                    values: hoursByDay,
                    maxValue: maxHours,
                    barColor: barColor,
                    gridColor: gridColor,
                    napsByDay: napsByDay,
                    progress: progress,
                    labelStyle:
                        Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurface.withValues(alpha: 0.6)) ??
                            const TextStyle(),
                    labelFor: widget.range == _Range.week
                        ? (i) => _DurationBarChart._weekdayLabels[dates[i].weekday % 7]
                        : (i) => dates[i].day % 5 == 0 ? '${dates[i].day}' : '',
                  ),
                ),
              );
            },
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
    required this.progress,
    required this.napsByDay,
  });

  final List<double?> values;
  final double maxValue;
  final Color barColor;
  final Color gridColor;
  final TextStyle labelStyle;
  final String Function(int index) labelFor;
  final List<double> progress;
  final List<Nap?> napsByDay;

  static const _napBarMaxHeight = 6.0;
  static const _napBarGap = 3.0;

  static List<Object?> _napSignature(List<Nap?> naps) =>
      naps.map((n) => n == null ? null : (n.id, n.status, n.duration)).toList();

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
    const yAxisWidth = 28.0;

    final hasNaps = napsByDay.any((n) => n != null);
    final napBandHeight = hasNaps ? _napBarMaxHeight + _napBarGap : 0.0;

    final chartTop = valueLabelHeight;
    final chartBottom = size.height - bottomLabelHeight - napBandHeight;
    final chartHeight = chartBottom - chartTop;
    final chartLeft = 0.0;
    final chartWidth = size.width - yAxisWidth;
    final axisLeft = chartWidth + 4;

    var axisMax = maxValue <= 0 ? 1.0 : maxValue;
    var step = (axisMax / 4).ceilToDouble();
    if (step <= 0) step = 1;
    axisMax = step * 4;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;

    for (var tick = 0; tick <= 4; tick++) {
      final tickValue = step * tick;
      final y = chartBottom - (tickValue / axisMax) * chartHeight;
      canvas.drawLine(Offset(chartLeft, y), Offset(chartWidth, y), gridPaint);
      final label = tickValue.round().toString();
      final tickPainter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.left,
      )..layout(maxWidth: yAxisWidth - 4);
      tickPainter.paint(canvas, Offset(axisLeft, y - tickPainter.height / 2));
    }

    final slotWidth = chartWidth / values.length;
    final barWidth = (slotWidth * 0.5).clamp(2.0, 24.0);
    final barPaint = Paint()..color = barColor;

    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      final slotCenter = chartLeft + slotWidth * i + slotWidth / 2;
      if (value != null) {
        final fullBarHeight = axisMax == 0 ? 0.0 : (value / axisMax) * chartHeight;
        final barHeight = fullBarHeight * progress[i];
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
        painter.paint(canvas, Offset(slotCenter - painter.width / 2, chartBottom + napBandHeight + 2));
      }

      final nap = napsByDay[i];
      if (nap != null) {
        final height = napBarHeightFor(nap.duration.inMinutes);
        final napPaint = Paint()..color = barColor.withValues(alpha: barColor.a * napOpacityFor(nap.status));
        final napRect = Rect.fromLTWH(slotCenter - barWidth / 2, chartBottom + _napBarGap, barWidth, height);
        canvas.drawRRect(RRect.fromRectAndRadius(napRect, const Radius.circular(2)), napPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BarChartPainter oldDelegate) {
    return oldDelegate.maxValue != maxValue ||
        oldDelegate.barColor != barColor ||
        oldDelegate.gridColor != gridColor ||
        !listEquals(oldDelegate.values, values) ||
        !listEquals(oldDelegate.progress, progress) ||
        !listEquals(_napSignature(oldDelegate.napsByDay), _napSignature(napsByDay));
  }
}

class _BedtimeDurationChart extends StatefulWidget {
  const _BedtimeDurationChart({required this.nights, required this.naps});

  final List<Night> nights;
  final List<Nap> naps;

  static const _lineDuration = Duration(milliseconds: 400);
  static const _dotDuration = Duration(milliseconds: 300);
  static const _dotStagger = Duration(milliseconds: 20);

  @override
  State<_BedtimeDurationChart> createState() => _BedtimeDurationChartState();
}

class _BedtimeDurationChartState extends State<_BedtimeDurationChart> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  bool _didStartInitialAnimation = false;

  Duration _totalDuration() {
    final dotsEnd = _BedtimeDurationChart._dotStagger * (widget.nights.length - 1) + _BedtimeDurationChart._dotDuration;
    return dotsEnd > _BedtimeDurationChart._lineDuration ? dotsEnd : _BedtimeDurationChart._lineDuration;
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _totalDuration());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // MediaQuery isn't available yet in initState, so the first start happens here instead.
    if (_didStartInitialAnimation) return;
    _didStartInitialAnimation = true;
    if (reduceMotion(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(_BedtimeDurationChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nights != widget.nights) {
      _controller.duration = _totalDuration();
      if (reduceMotion(context)) {
        _controller.value = 1;
      } else {
        _controller.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _lineProgress() {
    final totalMs = _totalDuration().inMilliseconds;
    final t = (_controller.value * totalMs) / _BedtimeDurationChart._lineDuration.inMilliseconds;
    return AppCurves.enter.transform(t.clamp(0.0, 1.0));
  }

  double _dotProgress(int index) {
    final totalMs = _totalDuration().inMilliseconds.toDouble();
    final startMs = _BedtimeDurationChart._dotStagger.inMilliseconds * index;
    final endMs = startMs + _BedtimeDurationChart._dotDuration.inMilliseconds;
    final elapsedMs = _controller.value * totalMs;
    final t = ((elapsedMs - startMs) / (endMs - startMs)).clamp(0.0, 1.0);
    return AppCurves.enter.transform(t);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final dotColor = Theme.of(context).brightness == Brightness.dark ? AppColorsDark.pine : AppColorsLight.pine;
    final gridColor = Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;

    final points = widget.nights.map((n) {
      final bedtime = n.startUtc.toLocal();
      return _ScatterPoint(x: hourOfEveningFor(bedtime), y: n.duration.inMinutes / 60);
    }).toList();

    final napPoints = widget.naps
        .map((n) => _NapAxisPoint(x: hourOfEveningFor(n.startUtc.toLocal()), status: n.status))
        .toList();

    final averageX = points.isEmpty ? null : points.fold<double>(0, (sum, p) => sum + p.x) / points.length;
    final labelStyle = Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurface.withValues(alpha: 0.6)) ??
        const TextStyle();
    final reduced = reduceMotion(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  final dotProgress = reduced ? List.filled(points.length, 1.0) : List.generate(points.length, _dotProgress);
                  final lineProgress = reduced ? 1.0 : _lineProgress();
                  return RepaintBoundary(
                    child: CustomPaint(
                      size: Size(constraints.maxWidth, constraints.maxHeight),
                      painter: _ScatterChartPainter(
                        points: points,
                        averageX: averageX,
                        dotColor: dotColor,
                        gridColor: gridColor,
                        labelStyle: labelStyle,
                        dotProgress: dotProgress,
                        lineProgress: lineProgress,
                        napPoints: napPoints,
                        napColor: colorScheme.primary,
                      ),
                    ),
                  );
                },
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

  @override
  bool operator ==(Object other) => other is _ScatterPoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);
}

class _NapAxisPoint {
  const _NapAxisPoint({required this.x, required this.status});

  final double x;
  final NapStatus status;

  @override
  bool operator ==(Object other) => other is _NapAxisPoint && other.x == x && other.status == status;

  @override
  int get hashCode => Object.hash(x, status);
}

class _ScatterChartPainter extends CustomPainter {
  _ScatterChartPainter({
    required this.points,
    required this.averageX,
    required this.dotColor,
    required this.gridColor,
    required this.labelStyle,
    required this.dotProgress,
    required this.lineProgress,
    required this.napPoints,
    required this.napColor,
  });

  final List<_ScatterPoint> points;
  final double? averageX;
  final Color dotColor;
  final Color gridColor;
  final TextStyle labelStyle;
  final List<double> dotProgress;
  final double lineProgress;
  final List<_NapAxisPoint> napPoints;
  final Color napColor;

  static const _maxX = 14.0; // 18:00 through 08:00 the next day.
  static const _minSpan = 4.0;
  static const _napBarWidth = 4.0;
  static const _napBarHeight = 4.0;
  static const _napBarGap = 2.0;

  static String _formatHourOfEvening(double x) {
    final totalMinutes = ((18 + x) * 60).round() % (24 * 60);
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
  }

  @override
  void paint(Canvas canvas, Size size) {
    const topLabelHeight = 14.0;
    const baseBottomLabelHeight = 18.0;
    const yAxisWidth = 32.0;
    final hasNaps = napPoints.isNotEmpty;
    final napBandHeight = hasNaps ? _napBarGap + _napBarHeight : 0.0;
    final bottomLabelHeight = baseBottomLabelHeight + napBandHeight;
    final chartTop = topLabelHeight;
    final chartHeight = size.height - bottomLabelHeight - chartTop;
    final chartLeft = 0.0;
    final chartWidth = size.width - yAxisWidth;
    final axisLeft = chartWidth + 4;

    var domainMin = points.isEmpty ? 0.0 : points.map((p) => p.x).fold<double>(_maxX, (min, x) => x < min ? x : min);
    var domainMax = points.isEmpty ? _minSpan : points.map((p) => p.x).fold<double>(0, (max, x) => x > max ? x : max);
    domainMin = domainMin.clamp(0.0, _maxX);
    domainMax = domainMax.clamp(0.0, _maxX);
    if (domainMax - domainMin < _minSpan) {
      final mid = (domainMin + domainMax) / 2;
      domainMin = (mid - _minSpan / 2).clamp(0.0, _maxX - _minSpan);
      domainMax = domainMin + _minSpan;
    }
    final domainWidth = domainMax - domainMin;

    double xFor(double value) => chartLeft + ((value.clamp(domainMin, domainMax) - domainMin) / domainWidth) * chartWidth;

    var maxY = points.map((p) => p.y).fold<double>(1, (max, y) => y > max ? y : max);
    var yStep = (maxY / 4).ceilToDouble();
    if (yStep <= 0) yStep = 1;
    maxY = yStep * 4;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    canvas.drawLine(Offset(chartLeft, chartTop), Offset(chartLeft, chartTop + chartHeight), gridPaint);
    canvas.drawLine(Offset(chartLeft, chartTop + chartHeight), Offset(chartWidth, chartTop + chartHeight), gridPaint);

    for (var tick = 0; tick <= 4; tick++) {
      final tickValue = yStep * tick;
      final y = chartTop + chartHeight - (tickValue / maxY) * chartHeight;
      final label = tickValue.round().toString();
      final tickPainter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.left,
      )..layout(maxWidth: yAxisWidth - 4);
      tickPainter.paint(canvas, Offset(axisLeft, y - tickPainter.height / 2));
    }

    if (averageX != null) {
      final targetX = xFor(averageX!);
      // Slides in from the chart's right edge to its final position, matching the RTL reading direction.
      final x = targetX + (chartWidth - targetX) * (1 - lineProgress);
      final dashPaint = Paint()
        ..color = dotColor.withValues(alpha: 0.6)
        ..strokeWidth = 1.5;
      const dashHeight = 4.0;
      const gap = 3.0;
      var y = chartTop;
      while (y < chartTop + chartHeight) {
        canvas.drawLine(Offset(x, y), Offset(x, (y + dashHeight).clamp(chartTop, chartTop + chartHeight)), dashPaint);
        y += dashHeight + gap;
      }

      final labelPainter = TextPainter(
        text: TextSpan(text: _formatHourOfEvening(averageX!), style: labelStyle.copyWith(color: dotColor)),
        textDirection: TextDirection.ltr,
      )..layout();
      labelPainter.paint(
        canvas,
        Offset((x - labelPainter.width / 2).clamp(chartLeft, chartWidth - labelPainter.width), 0),
      );
    }

    for (var i = 0; i < points.length; i++) {
      final point = points[i];
      final progress = dotProgress[i];
      final dx = xFor(point.x);
      final dy = chartTop + chartHeight - (point.y / maxY) * chartHeight;
      final scale = 0.9 + 0.1 * progress;
      final dotPaint = Paint()..color = dotColor.withValues(alpha: dotColor.a * progress);
      canvas.drawCircle(Offset(dx, dy), 4 * scale, dotPaint);
    }

    if (hasNaps) {
      for (final nap in napPoints) {
        final x = xFor(nap.x);
        final napPaint = Paint()..color = napColor.withValues(alpha: napColor.a * napOpacityFor(nap.status));
        final rect = Rect.fromLTWH(x - _napBarWidth / 2, chartTop + chartHeight + 2, _napBarWidth, _napBarHeight);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(1)), napPaint);
      }
    }

    final tickStep = domainWidth <= 6 ? 1.0 : (domainWidth <= 10 ? 2.0 : 4.0);
    var tickX = (domainMin / tickStep).ceil() * tickStep;
    final tickLabelY = chartTop + chartHeight + 2 + napBandHeight;
    while (tickX <= domainMax + 0.001) {
      final x = xFor(tickX);
      final text = _formatHourOfEvening(tickX).substring(0, 5);
      final painter = TextPainter(
        text: TextSpan(text: text, style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        Offset((x - painter.width / 2).clamp(chartLeft, chartWidth - painter.width), tickLabelY),
      );
      tickX += tickStep;
    }
  }

  @override
  bool shouldRepaint(covariant _ScatterChartPainter oldDelegate) {
    return oldDelegate.averageX != averageX ||
        oldDelegate.dotColor != dotColor ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.lineProgress != lineProgress ||
        oldDelegate.napColor != napColor ||
        !listEquals(oldDelegate.points, points) ||
        !listEquals(oldDelegate.dotProgress, dotProgress) ||
        !listEquals(oldDelegate.napPoints, napPoints);
  }
}
