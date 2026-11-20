import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/ui/theme/app_theme.dart';
import 'package:sheket/ui/widgets/time_wheel_sheet.dart';

void main() {
  Future<Future<TimeOfDay?> Function()> openSheet(WidgetTester tester) async {
    late Future<TimeOfDay?> result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                result = showTimeWheelSheet(
                  context,
                  initial: const TimeOfDay(hour: 23, minute: 0),
                  title: 'תחילת הטווח',
                );
              },
              child: const Text('בחר שעה'),
            ),
          ),
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.15)),
          child: child!,
        ),
      ),
    );
    await tester.tap(find.text('בחר שעה'));
    await tester.pumpAndSettle();
    return () => result;
  }

  testWidgets('fits a compact screen and lays out the wheels in RTL', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await openSheet(tester);
    final wheels = find.byType(ListWheelScrollView);
    final separator = tester.getCenter(find.text(':'));
    expect(tester.getCenter(wheels.first).dx, lessThan(separator.dx));
    expect(tester.getCenter(wheels.last).dx, greaterThan(separator.dx));
    expect(tester.getCenter(find.text('23')).dy, separator.dy);
    expect(
      tester.getCenter(
        find.descendant(of: wheels.last, matching: find.text('00')),
      ).dy,
      separator.dy,
    );
    expect(
      tester.getCenter(find.text('שעה')).dx,
      lessThan(tester.getCenter(find.text('דקות')).dx),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('keyboard changes both wheels and confirm returns the time', (
    tester,
  ) async {
    final result = await openSheet(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('אישור'));
    await tester.pumpAndSettle();
    expect(await result(), const TimeOfDay(hour: 22, minute: 5));
  });

  testWidgets('cancel returns null after a change', (tester) async {
    final result = await openSheet(tester);
    await tester.tap(find.text('05'));
    await tester.tap(find.text('ביטול'));
    await tester.pumpAndSettle();
    expect(await result(), isNull);
  });

  testWidgets(
    'minute rows have 12 five-minute values and individual semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await openSheet(tester);
      final wheel = tester.widget<ListWheelScrollView>(
        find.byType(ListWheelScrollView).last,
      );
      final controller = wheel.controller! as FixedExtentScrollController;
      for (var index = 0; index < 12; index++) {
        controller.jumpToItem(index);
        await tester.pumpAndSettle();
        final value = (index * 5).toString().padLeft(2, '0');
        final row = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'דקות' &&
              widget.properties.value == value,
        );
        expect(tester.getSemantics(row).value, value);
        expect(tester.widget<Semantics>(row).properties.selected, isTrue);
      }
      semantics.dispose();
    },
  );

  testWidgets('hours wheel wraps forward past 23 to 00 and 01', (
    tester,
  ) async {
    final result = await openSheet(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('אישור'));
    await tester.pumpAndSettle();
    expect(await result(), const TimeOfDay(hour: 1, minute: 0));
  });

  testWidgets('minutes wheel wraps forward from 55 to 00', (tester) async {
    await openSheet(tester);
    final wheel = tester.widget<ListWheelScrollView>(
      find.byType(ListWheelScrollView).last,
    );
    final controller = wheel.controller! as FixedExtentScrollController;
    controller.jumpToItem(11);
    await tester.pumpAndSettle();
    controller.jumpToItem(12);
    await tester.pumpAndSettle();
    expect(controller.selectedItem % 12, 0);
    final row = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          widget.properties.label == 'דקות' &&
          widget.properties.value == '00' &&
          widget.properties.selected == true,
    );
    expect(row, findsOneWidget);
  });

  testWidgets('three steps back from 23:00 land on 20', (tester) async {
    final result = await openSheet(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.tap(find.text('אישור'));
    await tester.pumpAndSettle();
    expect(await result(), const TimeOfDay(hour: 20, minute: 0));
  });
}
