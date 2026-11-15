import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/reminder_planner.dart';
import 'core/scan_clock.dart';
import 'core/usage_source.dart';
import 'data/demo_seed.dart';
import 'data/night_repository.dart';
import 'ui/screens/charts_screen.dart';
import 'ui/screens/permission_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/screens/today_screen.dart';
import 'ui/strings.dart';
import 'ui/theme/app_theme.dart';

class SheketApp extends StatelessWidget {
  SheketApp({super.key, UsageSource? usageSource, NightRepository? nightRepository})
      : usageSource = usageSource ?? PlatformUsageSource(),
        nightRepository = nightRepository ?? (kSeedDemo ? InMemoryNightRepository() : SqfliteNightRepository());

  final UsageSource usageSource;
  final NightRepository nightRepository;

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
        child: _NavShell(usageSource: usageSource, nightRepository: nightRepository),
      ),
    );
  }
}

class _NavShell extends StatefulWidget {
  const _NavShell({required this.usageSource, required this.nightRepository});

  final UsageSource usageSource;
  final NightRepository nightRepository;

  @override
  State<_NavShell> createState() => _NavShellState();
}

class _NavShellState extends State<_NavShell> {
  int _index = 0;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    if (kSeedDemo) {
      await seedDemoData(widget.nightRepository);
    } else {
      await widget.nightRepository.syncFromUsageSource(widget.usageSource);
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
        onOpenSettings: () => setState(() => _index = 2),
      ),
      ChartsScreen(repository: widget.nightRepository),
      SettingsScreen(usageSource: widget.usageSource, nightRepository: widget.nightRepository),
    ];
    return Scaffold(
      body: IndexedStack(index: _index, children: screens),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (value) => setState(() => _index = value),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.bedtime_outlined), selectedIcon: Icon(Icons.bedtime), label: AppStrings.navToday),
          NavigationDestination(icon: Icon(Icons.show_chart_outlined), selectedIcon: Icon(Icons.show_chart), label: AppStrings.navCharts),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: AppStrings.navSettings),
        ],
      ),
    );
  }
}
