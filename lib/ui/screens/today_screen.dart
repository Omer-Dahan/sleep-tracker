import 'package:flutter/material.dart';

import '../strings.dart';

class TodayScreen extends StatelessWidget {
  const TodayScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(AppStrings.todayTitle)),
      body: const Center(child: Text(AppStrings.todayPlaceholder)),
    );
  }
}
