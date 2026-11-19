import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/error_log.dart';
import '../../core/reminder_planner.dart';
import '../../data/night_repository.dart';

import '../../core/usage_source.dart';
import '../strings.dart';

/// Shows [child] once [usageSource] reports the usage-access permission is
/// granted; otherwise shows an explanation screen with a button to open the
/// system settings, re-checking whenever the app resumes.
class UsagePermissionGate extends StatefulWidget {
  const UsagePermissionGate({
    super.key,
    required this.usageSource,
    required this.child,
  });

  final UsageSource usageSource;
  final Widget child;

  @override
  State<UsagePermissionGate> createState() => _UsagePermissionGateState();
}

class _UsagePermissionGateState extends State<UsagePermissionGate>
    with WidgetsBindingObserver {
  bool? _granted;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check();
    }
  }

  Future<void> _check() async {
    final granted = await widget.usageSource.hasPermission();
    if (mounted) {
      setState(() => _granted = granted);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_granted == true) {
      return widget.child;
    }
    if (_granted == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return _PermissionExplanation(
      onOpenSettings: () async {
        await widget.usageSource.openPermissionSettings();
        await _check();
      },
    );
  }
}

class ReminderPermissionGate extends StatefulWidget {
  const ReminderPermissionGate({
    super.key,
    required this.nightRepository,
    required this.child,
  });

  final NightRepository nightRepository;
  final Widget child;

  @override
  State<ReminderPermissionGate> createState() => _ReminderPermissionGateState();
}

class _ReminderPermissionGateState extends State<ReminderPermissionGate> {
  late final Future<SharedPreferences> _preferences;
  bool _requesting = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) _preferences = SharedPreferences.getInstance();
  }

  Future<void> _request(SharedPreferences prefs) async {
    setState(() => _requesting = true);
    await prefs.setBool(ReminderPlanner.permissionAskedKey, true);
    final planner = ReminderPlanner(
      nightRepository: widget.nightRepository,
      notifications: FlutterLocalNotificationsPlugin(),
      prefs: prefs,
    );
    try {
      await planner.requestPermissions();
    } on PlatformException catch (error) {
      ErrorLog.instance.trace('reminder.permission_failed', error.code);
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return widget.child;
    return FutureBuilder<SharedPreferences>(
      future: _preferences,
      builder: (context, snapshot) {
        final prefs = snapshot.data;
        if (prefs == null) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (!_requesting &&
            prefs.getBool(ReminderPlanner.permissionAskedKey) == true) {
          return widget.child;
        }
        return _PermissionExplanation(
          icon: Icons.notifications_outlined,
          title: 'התראות משקט',
          body:
              'שקט שולחת תזכורת לפני השינה וסיכום אחרי היקיצה. '
              'כדי שהן יגיעו בזמן, צריך לאפשר התראות ותזמון מדויק.',
          buttonLabel: 'המשך להרשאות',
          onOpenSettings: _requesting ? null : () => _request(prefs),
        );
      },
    );
  }
}

class _PermissionExplanation extends StatelessWidget {
  const _PermissionExplanation({
    required this.onOpenSettings,
    this.icon = Icons.bedtime_outlined,
    this.title = AppStrings.permissionTitle,
    this.body = AppStrings.permissionBody,
    this.buttonLabel = AppStrings.permissionOpenSettings,
  });

  final Future<void> Function()? onOpenSettings;
  final IconData icon;
  final String title;
  final String body;
  final String buttonLabel;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(
                icon,
                size: 48,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                title,
                style: textTheme.headlineMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(
                body,
                style: textTheme.bodyLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              FilledButton(onPressed: onOpenSettings, child: Text(buttonLabel)),
            ],
          ),
        ),
      ),
    );
  }
}
