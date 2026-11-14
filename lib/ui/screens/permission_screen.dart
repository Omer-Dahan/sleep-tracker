import 'package:flutter/material.dart';

import '../../core/usage_source.dart';
import '../strings.dart';

/// Shows [child] once [usageSource] reports the usage-access permission is
/// granted; otherwise shows an explanation screen with a button to open the
/// system settings, re-checking whenever the app resumes.
class UsagePermissionGate extends StatefulWidget {
  const UsagePermissionGate({super.key, required this.usageSource, required this.child});

  final UsageSource usageSource;
  final Widget child;

  @override
  State<UsagePermissionGate> createState() => _UsagePermissionGateState();
}

class _UsagePermissionGateState extends State<UsagePermissionGate> with WidgetsBindingObserver {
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

class _PermissionExplanation extends StatelessWidget {
  const _PermissionExplanation({required this.onOpenSettings});

  final Future<void> Function() onOpenSettings;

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
              Icon(Icons.bedtime_outlined, size: 48, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 16),
              Text(
                AppStrings.permissionTitle,
                style: textTheme.headlineMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(
                AppStrings.permissionBody,
                style: textTheme.bodyLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: onOpenSettings,
                child: const Text(AppStrings.permissionOpenSettings),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
