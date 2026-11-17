import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/reminder_planner.dart';
import 'core/scan_clock.dart';
import 'core/sensor_source.dart';
import 'core/usage_source.dart';
import 'data/demo_seed.dart';
import 'data/night_repository.dart';
import 'ui/screens/charts_screen.dart';
import 'ui/screens/night_screen.dart';
import 'ui/screens/permission_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/screens/today_screen.dart';
import 'ui/strings.dart';
import 'ui/theme/app_theme.dart';
import 'ui/theme/motion.dart';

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

class SheketApp extends StatelessWidget {
  SheketApp({
    super.key,
    UsageSource? usageSource,
    NightRepository? nightRepository,
    SensorSource? sensorSource,
  }) : usageSource = usageSource ?? PlatformUsageSource(),
       nightRepository = nightRepository ?? (kSeedDemo ? InMemoryNightRepository() : SqfliteNightRepository()),
       sensorSource = sensorSource ?? PlatformSensorSource();

  final UsageSource usageSource;
  final NightRepository nightRepository;
  final SensorSource sensorSource;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppStrings.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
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
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: UsagePermissionGate(
        usageSource: usageSource,
        child: _NavShell(
          usageSource: usageSource,
          nightRepository: nightRepository,
          sensorSource: sensorSource,
        ),
      ),
    );
  }
}

class _NavShell extends StatefulWidget {
  const _NavShell({
    required this.usageSource,
    required this.nightRepository,
    required this.sensorSource,
  });

  final UsageSource usageSource;
  final NightRepository nightRepository;
  final SensorSource sensorSource;

  @override
  State<_NavShell> createState() => _NavShellState();
}

class _NavShellState extends State<_NavShell> with SingleTickerProviderStateMixin {
  int _index = 0;
  int? _previousIndex;
  int _direction = 1;
  bool _ready = false;
  late final AnimationController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = AnimationController(vsync: this, duration: AppDurations.tabSwitch);
    _prepare();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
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
      await widget.nightRepository.syncFromUsageSource(widget.usageSource);
      unawaited(widget.nightRepository.pruneLocalData());
      unawaited(ScanClock.record());
      unawaited(_scheduleMorningSummary());
    }
    if (mounted) setState(() => _ready = true);
  }

  /// Detects last night's unlock from the same usage-events window
  /// [NightRepository.syncFromUsageSource] just read, and schedules the
  /// morning summary off it. A no-op if no night is found.
  Future<void> _scheduleMorningSummary() async {
    final today = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
    final events = await widget.usageSource.queryEvents(
      today.subtract(const Duration(hours: 12)),
      today.add(const Duration(hours: 12)),
    );

    final prefs = await SharedPreferences.getInstance();
    final notifications = FlutterLocalNotificationsPlugin();
    try {
      await notifications.initialize(
        const InitializationSettings(android: AndroidInitializationSettings('ic_notification')),
      );
    } catch (_) {
      // A failed init must not crash the app; the summary just stays unavailable this session.
    }
    final planner = ReminderPlanner(
      nightRepository: widget.nightRepository,
      notifications: notifications,
      prefs: prefs,
    );
    await planner.handleScreenEvents(events);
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
        onOpenSettings: () => _selectTab(2),
      ),
      ChartsScreen(repository: widget.nightRepository),
      SettingsScreen(
        usageSource: widget.usageSource,
        nightRepository: widget.nightRepository,
        sensorSource: widget.sensorSource,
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
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: AppStrings.navSettings),
        ],
      ),
    );
  }
}
