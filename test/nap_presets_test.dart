import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sheket/core/nap_presets.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('parse falls back to the defaults when nothing is stored', () {
    expect(NapPresetStore.parse(null), defaultNapPresets);
  });

  test('parse falls back to the defaults on malformed JSON', () {
    expect(NapPresetStore.parse('not json'), defaultNapPresets);
  });

  test('parse falls back to the defaults on an empty list', () {
    expect(NapPresetStore.parse('[]'), defaultNapPresets);
  });

  test('parse falls back to the defaults when a stored preset is out of range', () {
    expect(NapPresetStore.parse('[{"name":"x","minutes":3}]'), defaultNapPresets);
  });

  test('parse keeps a valid stored list', () {
    final parsed = NapPresetStore.parse('[{"name":"מהירה","minutes":15}]');
    expect(parsed, [const NapPreset(name: 'מהירה', minutes: 15)]);
  });

  test('load and save round-trip through shared_preferences', () async {
    final prefs = await SharedPreferences.getInstance();
    const presets = [NapPreset(name: 'תנומה שלי', minutes: 25)];
    await NapPresetStore.save(prefs, presets);
    expect(await NapPresetStore.load(prefs), presets);
  });

  test('minutes validation enforces the 5-180 range and the step of 5', () {
    expect(isValidNapPresetMinutes(5), isTrue);
    expect(isValidNapPresetMinutes(180), isTrue);
    expect(isValidNapPresetMinutes(4), isFalse);
    expect(isValidNapPresetMinutes(181), isFalse);
    expect(isValidNapPresetMinutes(22), isFalse);
  });

  test('name validation enforces 1 to 24 characters', () {
    expect(isValidNapPresetName(''), isFalse);
    expect(isValidNapPresetName('א'), isTrue);
    expect(isValidNapPresetName('א' * 24), isTrue);
    expect(isValidNapPresetName('א' * 25), isFalse);
  });
}
