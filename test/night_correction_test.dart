import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/night_screen.dart';

void main() {
  testWidgets(
    'three identical corrections each save a single 15 minute shift',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final repository = InMemoryNightRepository();
      for (var day = 1; day <= 3; day++) {
        final start = DateTime(2026, 1, day, 23).toUtc();
        final end = DateTime(2026, 1, day + 1, 6).toUtc();
        final night = await repository.upsertNight(
          start: start,
          end: end,
          awakenings: 0,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: NightScreen(
              key: ValueKey(day),
              night: night,
              repository: repository,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final track = find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.painter.runtimeType.toString() == '_TimelinePainter',
        );
        final width = tester.getSize(track).width;
        final handle = find
            .byWidgetPredicate(
              (widget) =>
                  widget is GestureDetector &&
                  widget.onHorizontalDragUpdate != null,
            )
            .first;
        tester.widget<GestureDetector>(handle).onHorizontalDragUpdate!(
          DragUpdateDetails(
            delta: Offset(width * 15 / 780, 0),
            globalPosition: Offset.zero,
          ),
        );
        await tester.pump();
        await tester.ensureVisible(find.text('שמירת תיקון'));
        await tester.tap(find.text('שמירת תיקון'));
        await tester.pumpAndSettle();
        final saved = (await repository.latestNight())!;
        expect(saved.id, night.id);
        expect(saved.startUtc.difference(start), const Duration(minutes: 15));
        expect(saved.endUtc, end);
        expect(saved.corrected, isTrue);
        expect(saved.startUtc.isBefore(saved.endUtc), isTrue);
      }
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('offset_start_minutes'), 15);
    },
  );
}
