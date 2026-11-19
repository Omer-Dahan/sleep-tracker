import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sheket/data/night_repository.dart';
import 'package:sheket/ui/screens/night_screen.dart';
import 'package:sheket/ui/strings.dart';

Future<void> _pumpPhone(
  WidgetTester tester,
  NightRepository repository,
  Night night,
) async {
  await tester.binding.setSurfaceSize(const Size(360, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: NightScreen(night: night, repository: repository),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder get _handles => find.byWidgetPredicate(
  (widget) => widget is GestureDetector && widget.onHorizontalDragStart != null,
);

void main() {
  testWidgets('start handle drag saves corrected time on a 360px screen', (
    tester,
  ) async {
    final repository = InMemoryNightRepository();
    final start = DateTime(2026, 1, 1, 23).toUtc();
    final end = DateTime(2026, 1, 2, 6).toUtc();
    final night = await repository.upsertNight(
      start: start,
      end: end,
      awakenings: 0,
      segments: [NightSegment(startUtc: start, endUtc: end)],
    );
    await _pumpPhone(tester, repository, night);

    expect(find.text('23:00 עד 06:00'), findsOneWidget);
    expect(find.text(AppStrings.todayDragHint), findsOneWidget);
    final handle = tester.getRect(_handles.first);
    expect(handle.width, greaterThanOrEqualTo(44));
    expect(handle.height, greaterThanOrEqualTo(56));

    // Begin outside the old 20px hit area, over the screen-on block.
    await tester.dragFrom(
      handle.center - const Offset(16, 0),
      const Offset(60, 0),
    );
    await tester.pumpAndSettle();

    // The 286px track spans 13 hours, so 60px advances about 164 minutes.
    expect(find.text('01:43 עד 06:00'), findsOneWidget);
    final saved = (await repository.latestNight())!;
    expect(saved.id, night.id);
    expect(saved.startUtc.difference(start).inMinutes, 163);
    expect(saved.endUtc, end);
    expect(saved.corrected, isTrue);
  });

  testWidgets('a 20 minute night has two separate 44px drag targets', (
    tester,
  ) async {
    final repository = InMemoryNightRepository();
    final start = DateTime(2026, 1, 1, 23).toUtc();
    final end = start.add(const Duration(minutes: 20));
    final night = await repository.upsertNight(
      start: start,
      end: end,
      awakenings: 0,
    );
    await _pumpPhone(tester, repository, night);

    expect(_handles, findsNWidgets(2));
    final startRect = tester.getRect(_handles.first);
    final endRect = tester.getRect(_handles.last);
    expect(startRect.width, 44);
    expect(endRect.width, 44);
    expect(startRect.right, lessThanOrEqualTo(endRect.left));
  });

  testWidgets('failed drag save shows the Hebrew reason', (tester) async {
    final repository = InMemoryNightRepository();
    final start = DateTime(2026, 1, 1, 23).toUtc();
    final end = DateTime(2026, 1, 2, 6).toUtc();
    final night = await repository.upsertNight(
      start: start,
      end: end,
      awakenings: 0,
    );
    // The displayed night has since been removed from the repository.
    await _pumpPhone(tester, InMemoryNightRepository(), night);

    await tester.drag(_handles.last, const Offset(60, 0));
    await tester.pumpAndSettle();

    expect(find.text('23:00 עד 08:43'), findsOneWidget);
    expect(
      find.text('לא ניתן לשמור את התיקון כי הלילה כבר לא קיים.'),
      findsOneWidget,
    );
    expect(find.widgetWithText(FilledButton, 'שמירת תיקון'), findsOneWidget);
  });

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
