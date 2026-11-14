import 'package:flutter_test/flutter_test.dart';

import 'package:sheket/app.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/strings.dart';

void main() {
  testWidgets('nav shell shows the three tabs', (WidgetTester tester) async {
    await tester.pumpWidget(SheketApp(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
    ));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.navToday), findsWidgets);
    expect(find.text(AppStrings.navCharts), findsOneWidget);
    expect(find.text(AppStrings.navSettings), findsOneWidget);
  });
}
