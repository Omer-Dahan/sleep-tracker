import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/usage_source.dart';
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
        nightRepository = nightRepository ?? SqfliteNightRepository();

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
        return Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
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

  @override
  void initState() {
    super.initState();
    widget.nightRepository.syncFromUsageSource(widget.usageSource);
  }

  @override
  Widget build(BuildContext context) {
    final screens = [
      TodayScreen(repository: widget.nightRepository),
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
