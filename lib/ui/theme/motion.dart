import 'package:flutter/material.dart';

/// Motion tokens: durations, curves, and the reduced-motion check.
class AppDurations {
  static const instant = Duration.zero;
  static const press = Duration(milliseconds: 100);
  static const fast = Duration(milliseconds: 120);
  static const base = Duration(milliseconds: 200);
  static const tabSwitch = Duration(milliseconds: 220);
  static const slow = Duration(milliseconds: 280);
  static const route = Duration(milliseconds: 300);
  static const counter = Duration(milliseconds: 700);
}

class AppCurves {
  static const standard = Cubic(0.2, 0.0, 0.0, 1.0);
  static const enter = Curves.easeOutCubic;
  static const exit = Curves.easeInCubic;
  static const counter = Curves.easeOutQuint;
}

/// Spring for interactive, gesture-driven motion (drag, swipe, settle).
final SpringDescription gestureSpring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 500,
  ratio: 0.9,
);

/// Whether the platform has requested reduced motion.
bool reduceMotion(BuildContext context) => MediaQuery.of(context).disableAnimations;
