import 'package:flutter/material.dart';

import '../theme/motion.dart';

/// Scales [child] down slightly while pressed, independent of whatever
/// tap handler (InkWell, GestureDetector, ...) [child] already carries.
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.child});

  final Widget child;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapDown: (_) => _setPressed(true),
      onTapUp: (_) => _setPressed(false),
      onTapCancel: () => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? 0.985 : 1.0,
        duration: reduceMotion(context) ? Duration.zero : AppDurations.press,
        curve: AppCurves.standard,
        child: widget.child,
      ),
    );
  }
}
