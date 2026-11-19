import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/night_screen.dart';
import 'package:sheket/ui/theme/app_theme.dart';

void main() {
  testWidgets('records and removes a wake break after midnight', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = InMemoryNightRepository();
    final night = await repository.upsertNight(
      start: DateTime(2026, 11, 14, 23),
      end: DateTime(2026, 11, 15, 7),
      awakenings: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: NightScreen(night: night, repository: repository),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> pick(Finder button, int hour, int minute) async {
      await tap(button);
      final wheels = tester
          .widgetList<ListWheelScrollView>(find.byType(ListWheelScrollView))
          .toList();
      (wheels.first.controller! as FixedExtentScrollController).jumpToItem(
        hour,
      );
      (wheels.last.controller! as FixedExtentScrollController).jumpToItem(
        minute,
      );
      await tester.pumpAndSettle();
      await tap(find.text('אישור'));
    }

    await tap(find.text('הוספת הפסקת ערות'));
    await pick(find.text('תחילת ההפסקה'), 5, 30);
    await pick(find.text('סיום ההפסקה'), 8, 0);
    await tap(find.text('שמירת הפסקה'));
    expect(find.textContaining('בחר שעות בתוך הלילה'), findsOneWidget);
    expect((await repository.latestNight())!.breaks, isEmpty);

    await pick(find.text('סיום ההפסקה 08:00'), 6, 0);
    await tap(find.text('שמירת הפסקה'));
    expect(find.text('05:30 עד 06:00'), findsOneWidget);
    expect(find.text('7:30 · התעוררות אחת'), findsOneWidget);
    expect(find.text('0:30 ערות בהפסקות'), findsOneWidget);

    await tap(find.text('הסרת הפסקה'));
    expect(find.text('05:30 עד 06:00'), findsNothing);
    expect(find.text('8:00 · 0 התעוררויות'), findsOneWidget);
    expect((await repository.latestNight())!.breaks, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
