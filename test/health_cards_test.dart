import 'package:flutter_test/flutter_test.dart';
import 'package:sheket/core/health_cards.dart';
import 'package:sheket/ui/strings.dart';

void main() {
  test('every health tip action is a single sentence with no em/en dash', () {
    final actions = [
      AppStrings.todayTipFixedWakeTimeAction,
      AppStrings.todayTipEveningAnchorAction,
      AppStrings.todayTipCaffeineCutoffAction,
      AppStrings.todayTipEveningLightAction,
      AppStrings.todayTipKeepRhythmAction,
      AppStrings.todayTipsInsufficient,
    ];
    for (final action in actions) {
      expect(action.contains('\n'), isFalse, reason: '"$action" must not contain a newline');
      expect(
        '.'.allMatches(action).length,
        1,
        reason: '"$action" must contain exactly one terminal period',
      );
      expect(action.endsWith('.'), isTrue, reason: '"$action" must end with a period');
      expect(action.contains('—'), isFalse, reason: '"$action" must not contain an em dash');
      expect(action.contains('–'), isFalse, reason: '"$action" must not contain an en dash');
    }
  });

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
