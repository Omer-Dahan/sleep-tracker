import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'error_log.dart';

/// A named nap duration shown as a quick-pick chip on the nap tab.
class NapPreset {
  const NapPreset({required this.name, required this.minutes});

  final String name;
  final int minutes;

  NapPreset copyWith({String? name, int? minutes}) =>
      NapPreset(name: name ?? this.name, minutes: minutes ?? this.minutes);

  Map<String, Object?> toJson() => {'name': name, 'minutes': minutes};

  static NapPreset fromJson(Map<String, Object?> json) => NapPreset(
    name: json['name'] as String,
    minutes: json['minutes'] as int,
  );

  @override
  bool operator ==(Object other) =>
      other is NapPreset && other.name == name && other.minutes == minutes;

  @override
  int get hashCode => Object.hash(name, minutes);
}

const napPresetsKey = 'nap_presets';
const napPresetMinMinutes = 5;
const napPresetMaxMinutes = 180;
const napPresetMinuteStep = 5;
const napPresetMaxNameLength = 24;

const defaultNapPresets = [
  NapPreset(name: 'תנומה קצרה', minutes: 20),
  NapPreset(name: 'תנומה', minutes: 30),
  NapPreset(name: 'תנומה ארוכה', minutes: 45),
  NapPreset(name: 'מחזור שלם', minutes: 90),
];

bool isValidNapPresetMinutes(int minutes) =>
    minutes >= napPresetMinMinutes &&
    minutes <= napPresetMaxMinutes &&
    minutes % napPresetMinuteStep == 0;

/// The single key shared by the nap tab (the last chip picked) and the
/// Settings row (the default duration), so changing one is visible in the
/// other. Replaces the old per-screen `nap_default_minutes` key.
const napLastMinutesKey = 'nap_last_minutes';
const _legacyNapDefaultMinutesKey = 'nap_default_minutes';

/// Reads [napLastMinutesKey], migrating once from the legacy
/// `nap_default_minutes` key and guarding against a stored value outside
/// the allowed range (falls back to the first default preset and traces
/// `nap.default_invalid`).
Future<int> loadNapLastMinutes(SharedPreferences prefs) async {
  if (!prefs.containsKey(napLastMinutesKey)) {
    final legacy = prefs.getInt(_legacyNapDefaultMinutesKey);
    if (legacy != null) {
      await prefs.setInt(napLastMinutesKey, legacy);
      await prefs.remove(_legacyNapDefaultMinutesKey);
    }
  }
  final stored = prefs.getInt(napLastMinutesKey);
  if (stored == null) return defaultNapPresets.first.minutes;
  if (!isValidNapPresetMinutes(stored)) {
    ErrorLog.instance.trace('nap.default_invalid', 'minutes=$stored');
    return defaultNapPresets.first.minutes;
  }
  return stored;
}

bool isValidNapPresetName(String name) =>
    name.isNotEmpty && name.length <= napPresetMaxNameLength;

/// Reads and writes the user's nap presets in shared_preferences, as a JSON
/// list of `{name, minutes}`. Falls back to [defaultNapPresets] (and never
/// throws) when the stored value is missing or unparsable, since a bad
/// upgrade or a hand-edited prefs file must not blank the sheet.
class NapPresetStore {
  static List<NapPreset> parse(String? raw) {
    if (raw == null) return defaultNapPresets;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.isEmpty) {
        throw const FormatException('not a non-empty list');
      }
      final parsed = decoded
          .map((entry) => NapPreset.fromJson(entry as Map<String, Object?>))
          .toList();
      for (final preset in parsed) {
        if (!isValidNapPresetMinutes(preset.minutes) ||
            !isValidNapPresetName(preset.name)) {
          throw FormatException('invalid preset: ${preset.name}/${preset.minutes}');
        }
      }
      return parsed;
    } catch (error) {
      ErrorLog.instance.trace('nap_presets.parse_failed', '$error');
      return defaultNapPresets;
    }
  }

  static Future<List<NapPreset>> load(SharedPreferences prefs) async =>
      parse(prefs.getString(napPresetsKey));

  static Future<void> save(SharedPreferences prefs, List<NapPreset> presets) async {
    await prefs.setString(
      napPresetsKey,
      jsonEncode(presets.map((preset) => preset.toJson()).toList()),
    );
  }
}
