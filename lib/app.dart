import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/appearance_preferences.dart';
import 'core/clock_alarm.dart';
import 'core/error_log.dart';
import 'core/reminder_planner.dart';
import 'core/scan_clock.dart';
import 'core/sensor_source.dart';
import 'core/usage_source.dart';
import 'data/demo_seed.dart';
import 'data/night_repository.dart';
import 'ui/screens/charts_screen.dart';
import 'ui/screens/nap_screen.dart';
import 'ui/screens/night_screen.dart';
import 'ui/screens/permission_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/screens/today_screen.dart';
import 'ui/strings.dart';
import 'ui/theme/app_theme.dart';
import 'ui/theme/motion.dart';
import 'ui/theme/tokens.dart';

/// Push route for [NightScreen]: a fade with a short upward slide, used
/// instead of the platform default so the push reads as softer than a
/// screen swap. Still a plain [Navigator] push, so back button/gesture
/// behavior is untouched.
Route<void> nightScreenRoute(
  BuildContext context, {
  required Night night,
  required NightRepository repository,
  Object? heroTag,
}) {
  final duration = reduceMotion(context) ? Duration.zero : AppDurations.route;
  return PageRouteBuilder<void>(
    transitionDuration: duration,
    reverseTransitionDuration: duration,
    pageBuilder: (context, animation, secondaryAnimation) =>
        NightScreen(night: night, repository: repository, heroTag: heroTag),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(parent: animation, curve: AppCurves.enter, reverseCurve: AppCurves.exit);
      return FadeTransition(
        opacity: curved,
        child: AnimatedBuilder(
          animation: curved,
          builder: (context, _) => Transform.translate(
            offset: Offset(0, (1 - curved.value) * 12),
            child: child,
          ),
        ),
      );
    },
  );
}

class SheketApp extends StatefulWidget {
  SheketApp({
    super.key,
    UsageSource? usageSource,
    NightRepository? nightRepository,
    NapRepository? napRepository,
    SensorSource? sensorSource,
    this.now = DateTime.now,
  }) : usageSource = usageSource ?? PlatformUsageSource(),
       nightRepository = nightRepository ?? (kSeedDemo ? InMemoryNightRepository() : SqfliteNightRepository()),
       napRepository = napRepository ?? (kSeedDemo ? InMemoryNapRepository() : SqfliteNapRepository()),
       sensorSource = sensorSource ?? PlatformSensorSource();

  final UsageSource usageSource;
  final NightRepository nightRepository;
  final NapRepository napRepository;
  final SensorSource sensorSource;
  final DateTime Function() now;

  @override
  State<SheketApp> createState() => _SheketAppState();
}

class _SheketAppState extends State<SheketApp> with WidgetsBindingObserver {
  AppearancePreferences? _appearance;
  late final ClockAlarm _clockAlarm;
  Timer? _themeTimer;
  ThemeMode _themeMode = ThemeMode.light;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadAppearance();
    _clockAlarm = ClockAlarm(widget.nightRepository, widget.usageSource, widget.now);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _clockAlarm.foreground(true);
      }
    });
  }

  Future<void> _loadAppearance() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    _appearance = AppearancePreferences(prefs);
    _updateTheme();
  }

  Future<void> _saveAppearance(Enum value) async {
    final saved = _appearance!.save(value);
    _updateTheme();
    await saved;
  }

  void _updateTheme() {
    _themeTimer?.cancel();
    _themeTimer = null;
    final mode = _appearance?.mode ?? AppearanceMode.light;
    if (mode == AppearanceMode.scheduled) {
      final now = widget.now();
      final morning = DateTime(now.year, now.month, now.day, 7);
      final evening = DateTime(now.year, now.month, now.day, 21);
      final isLight = !now.isBefore(morning) && now.isBefore(evening);
      final next = now.isBefore(morning)
          ? morning
          : isLight
          ? evening
          : DateTime(now.year, now.month, now.day + 1, 7);
      _themeTimer = Timer(next.difference(now), _updateTheme);
      setState(() => _themeMode = isLight ? ThemeMode.light : ThemeMode.dark);
    } else {
      setState(() => _themeMode = mode == AppearanceMode.dark
          ? ThemeMode.dark
          : ThemeMode.light);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _updateTheme();
    _clockAlarm.foreground(state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _themeTimer?.cancel();
    _clockAlarm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = _appearance?.accent.color ?? AppColorsLight.terracotta;
    final headline = _appearance?.headline == AppearanceHeadline.heebo
        ? AppFonts.body
        : AppFonts.heading;
    final scale = _appearance?.textSize.factor ?? 1.0;
    return MaterialApp(
      title: AppStrings.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(accent: accent, headline: headline),
      darkTheme: AppTheme.dark(accent: accent, headline: headline),
      themeMode: _themeMode,
      locale: const Locale('he'),
      supportedLocales: const [Locale('he')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) {
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: AppTheme.systemOverlayStyle(Theme.of(context).brightness),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
              ),
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
      },
      home: UsagePermissionGate(
        usageSource: widget.usageSource,
        child: ReminderPermissionGate(
          nightRepository: widget.nightRepository,
          child: _NavShell(
            usageSource: widget.usageSource,
            nightRepository: widget.nightRepository,
            napRepository: widget.napRepository,
            sensorSource: widget.sensorSource,
            appearance: _appearance,
            clockAlarm: _clockAlarm,
            now: widget.now,
            onAppearanceChanged: _saveAppearance,
          ),
        ),
      ),
    );
  }
}

class _NavShell extends StatefulWidget {
  const _NavShell({
    required this.usageSource,
    required this.nightRepository,
    required this.napRepository,
    required this.sensorSource,
    required this.appearance,
    required this.clockAlarm,
    required this.now,
    required this.onAppearanceChanged,
  });

  final UsageSource usageSource;
  final NightRepository nightRepository;
  final NapRepository napRepository;
  final SensorSource sensorSource;
  final AppearancePreferences? appearance;
  final ClockAlarm clockAlarm;
  final DateTime Function() now;
  final ValueChanged<Enum> onAppearanceChanged;

  @override
  State<_NavShell> createState() => _NavShellState();
}

class _NavShellState extends State<_NavShell>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  int _index = 0;
  int? _previousIndex;
  int _direction = 1;
  bool _ready = false;
  Future<void> _reminderRefresh = Future.value();
  late final AnimationController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = AnimationController(vsync: this, duration: AppDurations.tabSwitch);
    WidgetsBinding.instance.addObserver(this);
    _prepare();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_ready && state == AppLifecycleState.resumed) {
      _refreshReminders(syncNight: true);
    }
  }

  void _refreshReminders({bool syncNight = false}) {
    _reminderRefresh = _reminderRefresh.then((_) async {
      if (!mounted) return;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        if (prefs.getBool(ReminderPlanner.permissionAskedKey) != true) {
          ErrorLog.instance.trace(
            'reminder.refresh_skipped',
            'reason=permission_not_requested',
          );
          return;
        }
        if (syncNight && !kSeedDemo && await widget.usageSource.hasPermission()) {
          await widget.nightRepository.syncFromUsageSource(
            widget.usageSource,
            sensorSource: widget.sensorSource,
            lookbackDays: 1,
            now: widget.now(),
          );
          // syncFromUsageSource already fires nightChanges for every night it
          // writes, but the Today screen that should reload may not have been
          // listening yet if the widget tree was recreated between the write
          // and now (e.g. a tab switch during the sync). Notify again so a
          // freshly mounted screen's listener still sees it.
          widget.nightRepository.notifyNightChanged();
        }
        final notifications = FlutterLocalNotificationsPlugin();
        await ReminderPlanner.initialize(notifications);
        final planner = ReminderPlanner(
          nightRepository: widget.nightRepository,
          notifications: notifications,
          prefs: prefs,
          usageSource: widget.usageSource,
          sensorSource: widget.sensorSource,
          clock: widget.now,
        );
        await planner.restoreEvening();
        await planner.rearmMorning();
      } on PlatformException catch (error) {
        ErrorLog.instance.trace('reminder.refresh_failed', error.code);
      } on MissingPluginException {
        ErrorLog.instance.trace('reminder.refresh_failed', 'missing_plugin');
      }
    });
  }

  void _selectTab(int value) {
    if (value == _index) return;
    final reduced = reduceMotion(context);
    final previous = _index;
    setState(() {
      _previousIndex = reduced ? null : previous;
      _direction = value > previous ? 1 : -1;
      _index = value;
    });
    if (!reduced) {
      _tabController.forward(from: 0).whenCompleteOrCancel(() {
        if (mounted) setState(() => _previousIndex = null);
      });
    }
  }

  /// Always returns the same shape (an [Opacity] around a [Transform]
  /// around [child]) regardless of transition state: letting the shape
  /// itself vary (e.g. returning [child] bare when at rest) would make the
  /// Visibility ancestor below remount [child] on every tab switch instead
  /// of preserving its state.
  Widget _tabLayer(int i, Widget child) {
    return AnimatedBuilder(
      animation: _tabController,
      builder: (context, animatedChild) {
        var opacity = 1.0;
        var dx = 0.0;
        if (_previousIndex != null && (i == _index || i == _previousIndex)) {
          final isIncoming = i == _index;
          final t = _tabController.value;
          opacity = isIncoming ? t : 1 - t;
          dx = isIncoming ? (1 - t) * 6 * _direction : -t * 6 * _direction;
        }
        return Opacity(
          opacity: opacity,
          child: Transform.translate(offset: Offset(dx, 0), child: animatedChild),
        );
      },
      child: child,
    );
  }

  Future<void> _prepare() async {
    if (kSeedDemo) {
      await seedDemoData(widget.nightRepository);
    } else {
      await widget.nightRepository.syncFromUsageSource(
        widget.usageSource,
        sensorSource: widget.sensorSource,
        now: widget.now(),
      );
      unawaited(widget.nightRepository.pruneLocalData());
      unawaited(widget.nightRepository.purgeMiddayNights());
      unawaited(ScanClock.record());
    }
    if (!mounted) return;
    _refreshReminders();
    await _reminderRefresh;
    if (mounted) setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final screens = [
      TodayScreen(
        repository: widget.nightRepository,
        usageSource: widget.usageSource,
        sensorSource: widget.sensorSource,
        napRepository: widget.napRepository,
        onOpenSettings: () => _selectTab(3),
      ),
      ChartsScreen(repository: widget.nightRepository, napRepository: widget.napRepository),
      NapScreen(repository: widget.napRepository, now: widget.now),
      SettingsScreen(
        usageSource: widget.usageSource,
        nightRepository: widget.nightRepository,
        napRepository: widget.napRepository,
        sensorSource: widget.sensorSource,
        appearance: widget.appearance,
        clockAlarm: widget.clockAlarm,
        onAppearanceChanged: widget.onAppearanceChanged,
      ),
    ];
    return Scaffold(
      body: Stack(
        children: [
          for (var i = 0; i < screens.length; i++)
            Positioned.fill(
              child: Visibility(
                maintainState: true,
                visible: i == _index || i == _previousIndex,
                child: _tabLayer(i, screens[i]),
              ),
            ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _selectTab,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.bedtime_outlined), selectedIcon: Icon(Icons.bedtime), label: AppStrings.navToday),
          NavigationDestination(icon: Icon(Icons.show_chart_outlined), selectedIcon: Icon(Icons.show_chart), label: AppStrings.navCharts),
          NavigationDestination(icon: Icon(Icons.timer_outlined), selectedIcon: Icon(Icons.timer), label: AppStrings.navNaps),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: AppStrings.navSettings),
        ],
      ),
    );
  }
}
