import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/error_log.dart';
import 'package:sheket/core/models.dart';
import 'package:sheket/core/sensor_source.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/nap_screen.dart';
import 'package:sheket/ui/screens/night_screen.dart';
import 'package:sheket/ui/screens/today_screen.dart';
import 'package:sheket/ui/strings.dart';
import 'package:sheket/ui/theme/app_theme.dart';

/// Wraps an [InMemoryNightRepository] so a test can stall or fail
/// [latestNight] on demand, to observe the Today screen mid-reload. Its own
/// [NightRepository.nightChanges] (not the delegate's) is what the screen
/// listens to, since `upsertNight` re-fires it after delegating.
class _FlakyNightRepository extends NightRepository {
  _FlakyNightRepository(this._delegate);

  final InMemoryNightRepository _delegate;

  /// When set, [latestNight] waits for this to complete before resolving.
  Completer<void>? stall;

  /// When true, the next [latestNight] call throws instead of resolving.
  bool failNext = false;

  @override
  Future<Night?> latestNight() async {
    final pending = stall;
    if (pending != null) await pending.future;
    if (failNext) {
      failNext = false;
      throw StateError('simulated reload failure');
    }
    return _delegate.latestNight();
  }

  @override
  Future<List<Night>> nightsSince(DateTime since) => _delegate.nightsSince(since);

  @override
  Future<Night> upsertNight({
    required DateTime start,
    required DateTime end,
    required int awakenings,
    List<NightSegment> segments = const [],
    bool corrected = false,
    bool overwriteCorrected = true,
    int? nightId,
  }) async {
    final night = await _delegate.upsertNight(
      start: start,
      end: end,
      awakenings: awakenings,
      segments: segments,
      corrected: corrected,
      overwriteCorrected: overwriteCorrected,
      nightId: nightId,
    );
    notifyNightChanged();
    return night;
  }

  @override
  Future<Night> addBreak(int nightId, NightBreak pause) => _delegate.addBreak(nightId, pause);

  @override
  Future<Night> removeBreak(int nightId, NightBreak pause) => _delegate.removeBreak(nightId, pause);

  @override
  Future<List<NightSegment>> segmentsForNight(int nightId) => _delegate.segmentsForNight(nightId);

  @override
  Future<void> applyCorroboration(int nightId, NightCorroboration corroboration) =>
      _delegate.applyCorroboration(nightId, corroboration);

  @override
  Future<void> deleteSensorEventsBefore(DateTime cutoff) => _delegate.deleteSensorEventsBefore(cutoff);

  @override
  Future<void> deleteOrphanSegments() => _delegate.deleteOrphanSegments();

  @override
  Future<void> purgeMiddayNights({PurgeMarker marker = const SharedPreferencesPurgeMarker()}) =>
      _delegate.purgeMiddayNights(marker: marker);
}

class _ThrowingUsageSource implements UsageSource {
  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> openPermissionSettings() async {}

  @override
  Future<List<ScreenEvent>> queryEvents(DateTime start, DateTime end) async {
    throw PlatformException(code: 'query_failed');
  }
}

Future<InMemoryNightRepository> _seededRepository() async {
  final repository = InMemoryNightRepository();
  final today = DateTime.now();
  for (var i = 6; i >= 0; i--) {
    final day = DateTime(today.year, today.month, today.day).subtract(Duration(days: i));
    await repository.upsertNight(
      start: day.subtract(const Duration(hours: 2, minutes: 20)),
      end: day.add(const Duration(hours: 6, minutes: 52)),
      awakenings: i == 0 ? 2 : 1,
    );
  }
  return repository;
}

Widget _wrap(Widget child, {ThemeData? theme}) {
  return MaterialApp(
    theme: theme ?? AppTheme.light(),
    locale: const Locale('he'),
    home: Directionality(textDirection: TextDirection.rtl, child: child),
  );
}

String _formatHoursMinutesForTest(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  return '$hours:${minutes.toString().padLeft(2, '0')}';
}

Future<(Night, List<Night>)> _loadedNightAndWeek(InMemoryNightRepository repository) async {
  final night = await repository.latestNight();
  final since = DateTime.now().subtract(const Duration(days: 6));
  final week = await repository.nightsSince(DateTime(since.year, since.month, since.day));
  return (night!, week);
}

void _expectEntranceFinalValues(WidgetTester tester, Night night, List<Night> week) {
  final heroDuration = _formatHoursMinutesForTest(night.duration);
  expect(find.text(heroDuration), findsAtLeastNWidgets(1));

  final avgDurationMinutes = week.map((n) => n.duration.inMinutes).reduce((a, b) => a + b) / week.length;
  final avgDuration = _formatHoursMinutesForTest(Duration(minutes: avgDurationMinutes.round()));
  expect(find.text(avgDuration), findsAtLeastNWidgets(1));

  final avgAwakeningsValue = week.map((n) => n.awakenings).reduce((a, b) => a + b) / week.length;
  final avgAwakenings = avgAwakeningsValue == avgAwakeningsValue.roundToDouble()
      ? avgAwakeningsValue.toStringAsFixed(0)
      : avgAwakeningsValue.toStringAsFixed(1);
  expect(find.text(avgAwakenings), findsOneWidget);

  expect(find.text(averageBedtimeLabel(week)), findsAtLeastNWidgets(1));

  // The seeded week's nights are all the same length, so every week bar
  // should be drawn at its full width once the entrance has resolved.
  final bars = tester.widgetList<FractionallySizedBox>(find.byType(FractionallySizedBox));
  expect(bars, isNotEmpty);
  for (final box in bars) {
    expect(box.widthFactor, closeTo(1.0, 1e-9));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('shows loading indicator before data arrives', (tester) async {
    final repository = InMemoryNightRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('shows empty state when there is no night yet', (tester) async {
    final repository = InMemoryNightRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.todayPlaceholder), findsOneWidget);
  });

  testWidgets('shows a nap-today fact row in the empty state when a nap exists today', (tester) async {
    final repository = InMemoryNightRepository();
    final napRepository = InMemoryNapRepository();
    final now = DateTime.now();
    await napRepository.startNap(
      start: now.subtract(const Duration(minutes: 20)),
      plannedMinutes: 20,
      ringAt: now,
    );
    final nap = await napRepository.runningNap();
    await napRepository.completeNap(nap!.id!, now);

    await tester.pumpWidget(_wrap(
      TodayScreen(repository: repository, usageSource: FakeUsageSource(), napRepository: napRepository),
    ));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.todayPlaceholder), findsOneWidget);
    expect(find.text(AppStrings.todayNapToday(20)), findsOneWidget);
  });

  testWidgets('shows no nap-today row in the empty state when there is no nap today', (tester) async {
    final repository = InMemoryNightRepository();
    await tester.pumpWidget(_wrap(
      TodayScreen(repository: repository, usageSource: FakeUsageSource(), napRepository: InMemoryNapRepository()),
    ));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.todayPlaceholder), findsOneWidget);
    expect(find.text(AppStrings.todayNapToday(20)), findsNothing);
  });

  testWidgets('shows a nap-today fact row only when a nap exists today', (tester) async {
    final repository = await _seededRepository();
    final napRepository = InMemoryNapRepository();
    final now = DateTime.now();
    await napRepository.startNap(
      start: now.subtract(const Duration(minutes: 20)),
      plannedMinutes: 20,
      ringAt: now,
    );
    final nap = await napRepository.runningNap();
    await napRepository.completeNap(nap!.id!, now);

    await tester.pumpWidget(_wrap(
      TodayScreen(repository: repository, usageSource: FakeUsageSource(), napRepository: napRepository),
    ));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.todayNapToday(20)), findsOneWidget);
  });

  testWidgets('shows no nap-today row when there is no nap today', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(
      TodayScreen(repository: repository, usageSource: FakeUsageSource(), napRepository: InMemoryNapRepository()),
    ));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.todayNapToday(20)), findsNothing);
  });

  testWidgets('renders seeded data with duration, summary line and week strip', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();

    expect(find.textContaining('·'), findsAtLeastNWidgets(1));
    expect(find.textContaining('עד'), findsAtLeastNWidgets(1));
    expect(find.text(AppStrings.todaySleepDuration), findsOneWidget);
    expect(find.text(AppStrings.todayLastNightTitle), findsOneWidget);
    expect(find.text(AppStrings.todayDragHint), findsOneWidget);
  });

  testWidgets(
    'entrance choreography renders final values on the first frame under reduced motion',
    (tester) async {
      final repository = await _seededRepository();
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: _wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump();
      }

      final (night, week) = await _loadedNightAndWeek(repository);
      _expectEntranceFinalValues(tester, night, week);
    },
  );

  testWidgets(
    'entrance choreography renders the same final values once the sequence finishes',
    (tester) async {
      final repository = await _seededRepository();
      await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
      for (var i = 0; i < 10; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 900));

      final (night, week) = await _loadedNightAndWeek(repository);
      _expectEntranceFinalValues(tester, night, week);
    },
  );

  testWidgets('shows the keep-rhythm health card for calm seeded data', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text(AppStrings.todayTipsTitle), 300);
    expect(find.text(AppStrings.todayTipsTitle), findsOneWidget);
    expect(find.text(AppStrings.todayTipKeepRhythmAction), findsOneWidget);
  });

  testWidgets('shows the fixed-wake-time health card with its citation for a short night', (tester) async {
    final repository = InMemoryNightRepository();
    final today = DateTime.now();
    for (var i = 6; i >= 0; i--) {
      final day = DateTime(today.year, today.month, today.day).subtract(Duration(days: i));
      await repository.upsertNight(
        start: day.subtract(const Duration(hours: 2, minutes: 20)),
        end: day.add(i == 0 ? const Duration(hours: 3, minutes: 40) : const Duration(hours: 6, minutes: 52)),
        awakenings: 1,
      );
    }
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text(AppStrings.todayTipsTitle), 300);
    expect(find.text(AppStrings.todayTipFixedWakeTimeAction), findsOneWidget);
    expect(find.textContaining('Watson et al.'), findsOneWidget);
  });

  testWidgets('shows the insufficient-history hint with a single night', (tester) async {
    final repository = InMemoryNightRepository();
    final today = DateTime.now();
    await repository.upsertNight(
      start: today.subtract(const Duration(hours: 2, minutes: 20)),
      end: today.add(const Duration(hours: 6, minutes: 52)),
      awakenings: 1,
    );
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text(AppStrings.todayTipsTitle), 300);
    expect(find.text(AppStrings.todayTipsInsufficient), findsOneWidget);
  });

  testWidgets('recovers the rescan button when the usage query fails', (tester) async {
    final repository = InMemoryNightRepository();
    await tester.pumpWidget(
      _wrap(TodayScreen(repository: repository, usageSource: _ThrowingUsageSource())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(AppStrings.todayRescanButton));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.todayRescanFailed), findsOneWidget);
    expect(find.text(AppStrings.todayRescanButton), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('does not overflow when text scaling is doubled', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
        child: _wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text(AppStrings.todayTipsTitle), 300);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a week row opens that night in the night screen', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();

    await tester.tap(find.text('א').first);
    await tester.pumpAndSettle();

    expect(find.byType(NightScreen), findsOneWidget);
    expect(find.text(AppStrings.todaySleepDuration), findsNothing);
  });

  testWidgets('returning after a midnight correction refreshes the same week row', (tester) async {
    final repository = InMemoryNightRepository();
    final today = DateTime.now();
    final sleepDay = DateTime(today.year, today.month, today.day - 1, 12);
    final start = DateTime(today.year, today.month, today.day - 1, 23);
    final end = DateTime(today.year, today.month, today.day, 6);
    final night = await repository.upsertNight(start: start, end: end, awakenings: 0);

    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
    await tester.pumpAndSettle();
    final weekday = ['א', 'ב', 'ג', 'ד', 'ה', 'ו', 'ש'][sleepDay.weekday % 7];
    final weekRow = find.text(weekday);
    await tester.scrollUntilVisible(weekRow, 200);
    await tester.tap(weekRow);
    await tester.pumpAndSettle();

    final startHandle = find.byWidgetPredicate(
      (widget) => widget is GestureDetector && widget.onHorizontalDragStart != null,
    ).first;
    await tester.drag(startHandle, const Offset(100, 0));
    await tester.pumpAndSettle();

    final saved = (await repository.nightForSleepDate(sleepDay))!;
    expect(saved.id, night.id);
    expect(saved.corrected, isTrue);
    expect(saved.startUtc.toLocal().day, today.day);
    expect(await repository.nightForSleepDate(DateTime(today.year, today.month, today.day, 12)), isNull);
    expect(await repository.nightsSince(sleepDay), hasLength(1));

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text(_formatHoursMinutesForTest(saved.duration)), findsAtLeastNWidgets(1));
    await tester.scrollUntilVisible(weekRow, 200);
    await tester.tap(weekRow);
    await tester.pumpAndSettle();
    expect(tester.widget<NightScreen>(find.byType(NightScreen)).night.startUtc, saved.startUtc);
  });

  testWidgets('renders seeded data in dark theme', (tester) async {
    final repository = await _seededRepository();
    await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource()), theme: AppTheme.dark()));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.todaySleepDuration), findsOneWidget);
  });

  testWidgets(
    'a resumed lifecycle with a night written in the meantime renders the new hours without recreating the state',
    (tester) async {
      final repository = InMemoryNightRepository();
      final today = DateTime.now();
      final day = DateTime(today.year, today.month, today.day);
      await repository.upsertNight(
        start: day.subtract(const Duration(hours: 2, minutes: 20)),
        end: day.add(const Duration(hours: 6, minutes: 52)),
        awakenings: 0,
      );

      await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
      await tester.pumpAndSettle();

      final before = await repository.latestNight();
      expect(find.text(_formatHoursMinutesForTest(before!.duration)), findsAtLeastNWidgets(1));
      final stateBefore = tester.state(find.byType(TodayScreen));

      await repository.upsertNight(
        start: day.subtract(const Duration(hours: 2, minutes: 20)),
        end: day.add(const Duration(hours: 4)),
        awakenings: 0,
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      final after = await repository.latestNight();
      expect(after!.duration, isNot(before.duration));
      expect(find.text(_formatHoursMinutesForTest(after.duration)), findsAtLeastNWidgets(1));
      expect(find.text(_formatHoursMinutesForTest(before.duration)), findsNothing);
      expect(tester.state(find.byType(TodayScreen)), same(stateBefore));
    },
  );

  testWidgets(
    'a night written while the screen is visible reloads once, not once per repository event',
    (tester) async {
      final repository = await _seededRepository();
      await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
      await tester.pumpAndSettle();

      final linesBefore = ErrorLog.instance.lines.length;
      final today = DateTime.now();
      final day = DateTime(today.year, today.month, today.day);
      final f1 = repository.upsertNight(
        start: day.subtract(const Duration(hours: 2)),
        end: day.add(const Duration(hours: 5)),
        awakenings: 0,
      );
      final f2 = repository.upsertNight(
        start: day.subtract(const Duration(hours: 2)),
        end: day.add(const Duration(hours: 6)),
        awakenings: 0,
      );
      final f3 = repository.upsertNight(
        start: day.subtract(const Duration(hours: 2)),
        end: day.add(const Duration(hours: 7)),
        awakenings: 0,
      );
      await Future.wait([f1, f2, f3]);
      await tester.pumpAndSettle();

      final reloadLines = ErrorLog.instance.lines
          .skip(linesBefore)
          .where((line) => line.contains('today.reload') && line.contains('reason=night_written'))
          .toList();
      // Three writes land while the first reload they triggered is still in
      // flight, so they collapse to that reload plus a single trailing one —
      // never one reload per write.
      expect(reloadLines.length, 2);

      final after = await repository.latestNight();
      expect(find.text(_formatHoursMinutesForTest(after!.duration)), findsAtLeastNWidgets(1));
    },
  );

  testWidgets(
    'an in-flight reload keeps the previous content and does not flash the spinner',
    (tester) async {
      final delegate = InMemoryNightRepository();
      final today = DateTime.now();
      final day = DateTime(today.year, today.month, today.day);
      await delegate.upsertNight(
        start: day.subtract(const Duration(hours: 2, minutes: 20)),
        end: day.add(const Duration(hours: 6, minutes: 52)),
        awakenings: 0,
      );
      final repository = _FlakyNightRepository(delegate);

      await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
      await tester.pumpAndSettle();

      final before = await delegate.latestNight();
      expect(find.text(_formatHoursMinutesForTest(before!.duration)), findsAtLeastNWidgets(1));

      await delegate.upsertNight(
        start: day.subtract(const Duration(hours: 2, minutes: 20)),
        end: day.add(const Duration(hours: 4)),
        awakenings: 0,
      );
      repository.stall = Completer<void>();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(_formatHoursMinutesForTest(before.duration)), findsAtLeastNWidgets(1));

      repository.stall!.complete();
      await tester.pumpAndSettle();

      final after = await delegate.latestNight();
      expect(find.text(_formatHoursMinutesForTest(after!.duration)), findsAtLeastNWidgets(1));
      expect(find.text(_formatHoursMinutesForTest(before.duration)), findsNothing);
    },
  );

  testWidgets(
    'a failed reload keeps the previous content and traces the failure',
    (tester) async {
      final delegate = InMemoryNightRepository();
      final today = DateTime.now();
      final day = DateTime(today.year, today.month, today.day);
      await delegate.upsertNight(
        start: day.subtract(const Duration(hours: 2, minutes: 20)),
        end: day.add(const Duration(hours: 6, minutes: 52)),
        awakenings: 0,
      );
      final repository = _FlakyNightRepository(delegate);

      await tester.pumpWidget(_wrap(TodayScreen(repository: repository, usageSource: FakeUsageSource())));
      await tester.pumpAndSettle();

      final before = await delegate.latestNight();
      expect(find.text(_formatHoursMinutesForTest(before!.duration)), findsAtLeastNWidgets(1));

      final linesBefore = ErrorLog.instance.lines.length;
      repository.failNext = true;

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text(_formatHoursMinutesForTest(before.duration)), findsAtLeastNWidgets(1));
      expect(find.byType(CircularProgressIndicator), findsNothing);

      final failureLines = ErrorLog.instance.lines
          .skip(linesBefore)
          .where((line) => line.contains('today.reload_failed') && line.contains('reason=resumed'))
          .toList();
      expect(failureLines, isNotEmpty);
    },
  );

  group('normalizeBarHeight', () {
    test('equal values draw every present night at full height', () {
      final minutes = List.filled(7, 455);
      for (var i = 0; i < 7; i++) {
        expect(normalizeBarHeight(minutes, i), 1.0);
      }
    });

    test('a 25 minute spread scales proportionally between the floor and 1.0', () {
      // 7:35, 7:40, 7:55, 8:15 (the max), 7:55, 7:35, 7:50 — 25 minute spread.
      final minutes = [455, 460, 475, 495, 475, 455, 470];
      const floor = 0.25;
      const min = 455;
      const max = 495;
      for (var i = 0; i < minutes.length; i++) {
        final expected = floor + (1 - floor) * (minutes[i] - min) / (max - min);
        expect(normalizeBarHeight(minutes, i), closeTo(expected, 1e-9));
      }
      expect(normalizeBarHeight(minutes, 0), lessThan(normalizeBarHeight(minutes, 3)));
      expect(normalizeBarHeight(minutes, 3), 1.0);
      expect(normalizeBarHeight(minutes, 0), closeTo(floor, 1e-9));
    });

    test('a 6 hour spread puts the shortest night near the floor and the longest at 1.0', () {
      final minutes = [120, 480, null, null, null, null, null];
      expect(normalizeBarHeight(minutes, 0), closeTo(0.25, 1e-9));
      expect(normalizeBarHeight(minutes, 1), 1.0);
    });

    test('a missing night draws nothing, keeping the empty cell', () {
      final minutes = [455, null, 480, 455, 455, 455, 455];
      expect(normalizeBarHeight(minutes, 1), 0.0);
    });

    test('a single present night draws at full height', () {
      final minutes = [null, null, null, 455, null, null, null];
      expect(normalizeBarHeight(minutes, 3), 1.0);
    });
  });

  group('averageBedtimeLabel', () {
    Night nightAt(int hour, int minute) {
      final start = DateTime(2026, 1, 1, hour, minute);
      return Night(startUtc: start, endUtc: start.add(const Duration(hours: 7)), awakenings: 0, createdAt: start);
    }

    test('bedtimes either side of midnight average to a time near midnight', () {
      final week = [nightAt(23, 30), nightAt(0, 30)];
      expect(averageBedtimeLabel(week), '00:00');
    });

    test('bedtimes both before midnight average normally', () {
      final week = [nightAt(22, 0), nightAt(23, 0)];
      expect(averageBedtimeLabel(week), '22:30');
    });

    test('bedtimes both after midnight average normally', () {
      final week = [nightAt(1, 0), nightAt(2, 0)];
      expect(averageBedtimeLabel(week), '01:30');
    });

    test('an empty week keeps the placeholder', () {
      expect(averageBedtimeLabel(const []), '–');
    });
  });
}
