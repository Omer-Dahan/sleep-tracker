import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppearanceMode { light, dark, scheduled }

enum AppearanceTextSize {
  small(0.9),
  normal(1.0),
  large(1.15);

  const AppearanceTextSize(this.factor);

  final double factor;
}

enum AppearanceAccent {
  terracotta(Color(0xFFB5624A)),
  pine(Color(0xFF3F6659)),
  charcoal(Color(0xFF3A3733));

  const AppearanceAccent(this.color);

  final Color color;
}

enum AppearanceHeadline { frankRuhlLibre, heebo }

class AppearancePreferences {
  const AppearancePreferences(this._prefs);

  final SharedPreferences _prefs;

  AppearanceMode get mode => _read(AppearanceMode.values, AppearanceMode.light);
  AppearanceTextSize get textSize =>
      _read(AppearanceTextSize.values, AppearanceTextSize.normal);
  AppearanceAccent get accent =>
      _read(AppearanceAccent.values, AppearanceAccent.terracotta);
  AppearanceHeadline get headline =>
      _read(AppearanceHeadline.values, AppearanceHeadline.frankRuhlLibre);

  Future<bool> save(Enum value) => _prefs.setString(_key(value), value.name);

  T _read<T extends Enum>(List<T> values, T fallback) {
    final name = _prefs.getString(_key(fallback));
    return values.where((value) => value.name == name).firstOrNull ?? fallback;
  }

  static String _key(Enum value) => switch (value) {
    AppearanceMode() => 'appearance_mode',
    AppearanceTextSize() => 'appearance_text_size',
    AppearanceAccent() => 'appearance_accent',
    AppearanceHeadline() => 'appearance_headline',
    _ => throw ArgumentError.value(value),
  };
}
