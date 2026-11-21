import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/app.dart';
import 'package:sheket/core/usage_source.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/nap_screen.dart';
import 'package:sheket/ui/strings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => call.method == 'initialize' ? true : null,
    );
  });

  testWidgets('nav shell shows the four tabs', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(SheketApp(
      usageSource: FakeUsageSource(),
      nightRepository: InMemoryNightRepository(),
      napRepository: InMemoryNapRepository(),
    ));
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.navToday), findsWidgets);
    expect(find.text(AppStrings.navCharts), findsOneWidget);
    expect(find.text(AppStrings.navNaps), findsOneWidget);
    expect(find.text(AppStrings.navSettings), findsOneWidget);
  });
}
