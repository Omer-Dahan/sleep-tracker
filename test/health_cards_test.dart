import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/core/health_cards.dart';

void main() {
  test('every HealthCardId has exactly one card', () {
    for (final id in HealthCardId.values) {
      final matches = healthCards.where((card) => card.id == id);
      expect(matches.length, 1, reason: 'expected exactly one card for $id');
    }
  });

  test('every sourceLine is non-empty', () {
    for (final card in healthCards) {
      expect(card.sourceLine.trim(), isNotEmpty);
    }
  });

  test('no duplicate ids', () {
    final ids = healthCards.map((card) => card.id).toList();
    expect(ids.toSet().length, ids.length);
  });

  test('every trigger is used', () {
    final usedTriggers = healthCards.map((card) => card.trigger).toSet();
    for (final trigger in HealthCardTrigger.values) {
      expect(usedTriggers.contains(trigger), isTrue, reason: 'expected $trigger to be used');
    }
  });

  test('cardFor returns the matching card', () {
    for (final id in HealthCardId.values) {
      expect(cardFor(id).id, id);
    }
  });
}
