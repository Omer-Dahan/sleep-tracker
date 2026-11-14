import 'package:flutter/material.dart';

import '../strings.dart';

class ChartsScreen extends StatelessWidget {
  const ChartsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(AppStrings.chartsTitle)),
      body: const Center(child: Text(AppStrings.chartsPlaceholder)),
    );
  }
}
