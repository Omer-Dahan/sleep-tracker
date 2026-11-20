import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';

const _rowHeight = 48.0;
const _wheelWidth = 72.0;

Future<TimeOfDay?> showTimeWheelSheet(
  BuildContext context, {
  required TimeOfDay initial,
  required String title,
  bool exactMinutes = false,
}) {
  return showModalBottomSheet<TimeOfDay>(
    context: context,
    backgroundColor: Theme.of(context).colorScheme.surface,
    elevation: 0,
    showDragHandle: false,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => _TimeWheelSheet(
      initial: initial,
      title: title,
      minuteStep: exactMinutes ? 1 : 5,
    ),
  );
}

class _TimeWheelSheet extends StatefulWidget {
  const _TimeWheelSheet({
    required this.initial,
    required this.title,
    required this.minuteStep,
  });

  final TimeOfDay initial;
  final String title;
  final int minuteStep;

  @override
  State<_TimeWheelSheet> createState() => _TimeWheelSheetState();
}

class _TimeWheelSheetState extends State<_TimeWheelSheet> {
  late final _hours = FixedExtentScrollController(
    initialItem: widget.initial.hour,
  );
  late final _minutes = FixedExtentScrollController(
    initialItem: widget.initial.minute ~/ widget.minuteStep,
  );

  @override
  void dispose() {
    _hours.dispose();
    _minutes.dispose();
    super.dispose();
  }

  void _confirm() {
    Navigator.pop(
      context,
      TimeOfDay(
        hour: _hours.selectedItem % 24,
        minute: (_minutes.selectedItem % (60 ~/ widget.minuteStep)) *
            widget.minuteStep,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.xxl,
            AppSpacing.xl,
            AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                header: true,
                child: Text(
                  widget.title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontFamily: AppFonts.heading,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              const Directionality(
                textDirection: TextDirection.ltr,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: _wheelWidth,
                      child: Text('שעה', textAlign: TextAlign.center),
                    ),
                    SizedBox(width: AppSpacing.xl),
                    SizedBox(
                      width: _wheelWidth,
                      child: Text('דקות', textAlign: TextAlign.center),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Stack(
                alignment: Alignment.center,
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.08),
                        border: Border.symmetric(
                          horizontal: BorderSide(
                            color: theme.brightness == Brightness.dark
                                ? AppColorsDark.cardBorder
                                : AppColorsLight.cardBorder,
                            width: 0,
                          ),
                        ),
                      ),
                      child: const SizedBox(height: _rowHeight),
                    ),
                  ),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _TimeWheel(
                          label: 'שעה',
                          controller: _hours,
                          count: 24,
                          step: 1,
                          autofocus: true,
                        ),
                        SizedBox(
                          width: AppSpacing.xl,
                          child: ExcludeSemantics(
                            child: Text(
                              ':',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontFamily: AppFonts.body,
                              ),
                            ),
                          ),
                        ),
                        _TimeWheel(
                          label: 'דקות',
                          controller: _minutes,
                          count: 60 ~/ widget.minuteStep,
                          step: widget.minuteStep,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onSurface,
                    ),
                    child: const Text('ביטול'),
                  ),
                  TextButton(
                    onPressed: _confirm,
                    style: TextButton.styleFrom(
                      foregroundColor: colors.primary,
                    ),
                    child: const Text('אישור'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TimeWheel extends StatefulWidget {
  const _TimeWheel({
    required this.label,
    required this.controller,
    required this.count,
    required this.step,
    this.autofocus = false,
  });

  final String label;
  final FixedExtentScrollController controller;
  final int count;
  final int step;
  final bool autofocus;

  @override
  State<_TimeWheel> createState() => _TimeWheelState();
}

class _TimeWheelState extends State<_TimeWheel> {
  late int _selected = widget.controller.initialItem % widget.count;
  bool _showFocus = false;

  void _select(int index) {
    widget.controller.jumpToItem(index);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FocusableActionDetector(
      autofocus: widget.autofocus,
      onShowFocusHighlight: (show) => setState(() => _showFocus = show),
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowUp): _MoveWheel(-1),
        SingleActivator(LogicalKeyboardKey.arrowDown): _MoveWheel(1),
      },
      actions: {
        _MoveWheel: CallbackAction<_MoveWheel>(
          onInvoke: (intent) => _select(_selected + intent.offset),
        ),
      },
      child: SizedBox(
        width: _wheelWidth,
        height: _rowHeight * 3,
        child: ListWheelScrollView.useDelegate(
          controller: widget.controller,
          itemExtent: _rowHeight,
          physics: const FixedExtentScrollPhysics(),
          onSelectedItemChanged: (index) =>
              setState(() => _selected = index % widget.count),
          childDelegate: ListWheelChildLoopingListDelegate(
            children: List.generate(widget.count, (index) {
              final value = (index * widget.step).toString().padLeft(2, '0');
              final selected = index == _selected;
              return Semantics(
                container: true,
                excludeSemantics: true,
                label: widget.label,
                value: value,
                selected: selected,
                onTap: () => _select(index),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _select(index),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: _showFocus && selected
                          ? Border.all(color: colors.primary)
                          : null,
                    ),
                    child: Center(
                      child: Text(
                        value,
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontFamily: AppFonts.body,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: selected
                              ? colors.onSurface
                              : colors.onSurface.withValues(alpha: 0.68),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _MoveWheel extends Intent {
  const _MoveWheel(this.offset);

  final int offset;
}
