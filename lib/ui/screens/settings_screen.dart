import 'package:flutter/material.dart';

import '../strings.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(AppStrings.settingsTitle)),
      body: const Center(child: Text(AppStrings.settingsPlaceholder)),
    );
  }
}
