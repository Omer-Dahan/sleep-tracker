import 'package:flutter/material.dart';

import '../../core/health_card_selection.dart' as selection;
import '../../core/health_cards.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';

/// Shows the sourced health cards selected for [night], or a muted hint
/// when there is not yet enough history to judge weekly patterns.
class HealthCardsSection extends StatelessWidget {
  const HealthCardsSection({super.key, required this.night, required this.week});

  final Night night;
  final List<Night> week;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final selected = selection.selectHealthCards(night: night, week: week);

    final cards = selected.map((card) {
      switch (card) {
        case selection.HealthCard.fixedWakeTime:
          return cardFor(HealthCardId.fixedWakeTime);
        case selection.HealthCard.eveningAnchor:
          return cardFor(HealthCardId.eveningAnchor);
        case selection.HealthCard.caffeineCutoff:
          return cardFor(HealthCardId.caffeineCutoff);
        case selection.HealthCard.eveningLight:
          return cardFor(HealthCardId.eveningLight);
        case selection.HealthCard.keepRhythm:
          return cardFor(HealthCardId.keepRhythm);
        case selection.HealthCard.napLength:
          return cardFor(HealthCardId.napLength);
        case selection.HealthCard.roomTemperature:
          return cardFor(HealthCardId.roomTemperature);
        case selection.HealthCard.alcohol:
          return cardFor(HealthCardId.alcohol);
        case selection.HealthCard.screens:
          return cardFor(HealthCardId.screens);
        case selection.HealthCard.exerciseTiming:
          return cardFor(HealthCardId.exerciseTiming);
      }
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(AppStrings.todayTipsTitle, style: textTheme.titleMedium),
        const SizedBox(height: AppSpacing.md),
        if (cards.isEmpty || !selection.hasEnoughHistory(week))
          Text(AppStrings.todayTipsInsufficient, style: textTheme.bodyMedium?.copyWith(color: muted))
        else
          Column(
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(height: AppSpacing.md),
                _HealthCardTile(card: cards[i]),
              ],
            ],
          ),
      ],
    );
  }
}

class _HealthCardTile extends StatelessWidget {
  const _HealthCardTile({required this.card});

  final HealthCard card;

  String get _title {
    switch (card.id) {
      case HealthCardId.fixedWakeTime:
        return AppStrings.todayTipFixedWakeTimeTitle;
      case HealthCardId.eveningAnchor:
        return AppStrings.todayTipEveningAnchorTitle;
      case HealthCardId.caffeineCutoff:
        return AppStrings.todayTipCaffeineCutoffTitle;
      case HealthCardId.eveningLight:
        return AppStrings.todayTipEveningLightTitle;
      case HealthCardId.keepRhythm:
        return AppStrings.todayTipKeepRhythmTitle;
      case HealthCardId.napLength:
        return AppStrings.todayTipNapLengthTitle;
      case HealthCardId.roomTemperature:
        return AppStrings.todayTipRoomTemperatureTitle;
      case HealthCardId.alcohol:
        return AppStrings.todayTipAlcoholTitle;
      case HealthCardId.screens:
        return AppStrings.todayTipScreensTitle;
      case HealthCardId.exerciseTiming:
        return AppStrings.todayTipExerciseTimingTitle;
    }
  }

  String get _body {
    switch (card.id) {
      case HealthCardId.fixedWakeTime:
        return AppStrings.todayTipFixedWakeTimeBody;
      case HealthCardId.eveningAnchor:
        return AppStrings.todayTipEveningAnchorBody;
      case HealthCardId.caffeineCutoff:
        return AppStrings.todayTipCaffeineCutoffBody;
      case HealthCardId.eveningLight:
        return AppStrings.todayTipEveningLightBody;
      case HealthCardId.keepRhythm:
        return AppStrings.todayTipKeepRhythmBody;
      case HealthCardId.napLength:
        return AppStrings.todayTipNapLengthBody;
      case HealthCardId.roomTemperature:
        return AppStrings.todayTipRoomTemperatureBody;
      case HealthCardId.alcohol:
        return AppStrings.todayTipAlcoholBody;
      case HealthCardId.screens:
        return AppStrings.todayTipScreensBody;
      case HealthCardId.exerciseTiming:
        return AppStrings.todayTipExerciseTimingBody;
    }
  }

  String get _action {
    switch (card.id) {
      case HealthCardId.fixedWakeTime:
        return AppStrings.todayTipFixedWakeTimeAction;
      case HealthCardId.eveningAnchor:
        return AppStrings.todayTipEveningAnchorAction;
      case HealthCardId.caffeineCutoff:
        return AppStrings.todayTipCaffeineCutoffAction;
      case HealthCardId.eveningLight:
        return AppStrings.todayTipEveningLightAction;
      case HealthCardId.keepRhythm:
        return AppStrings.todayTipKeepRhythmAction;
      case HealthCardId.napLength:
        return AppStrings.todayTipNapLengthAction;
      case HealthCardId.roomTemperature:
        return AppStrings.todayTipRoomTemperatureAction;
      case HealthCardId.alcohol:
        return AppStrings.todayTipAlcoholAction;
      case HealthCardId.screens:
        return AppStrings.todayTipScreensAction;
      case HealthCardId.exerciseTiming:
        return AppStrings.todayTipExerciseTimingAction;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cardBorder = Theme.of(context).brightness == Brightness.dark
        ? AppColorsDark.cardBorder
        : AppColorsLight.cardBorder;
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);

    return Semantics(
      container: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          border: Border.all(color: cardBorder, width: 1),
          borderRadius: BorderRadius.circular(AppRadii.card),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_title, style: textTheme.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            Text(_body, style: textTheme.bodyMedium),
            const SizedBox(height: AppSpacing.xs),
            Text(_action, style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: AppSpacing.xs),
            Text(
              AppStrings.todayTipsSourcePrefix + card.sourceLine,
              style: textTheme.bodySmall?.copyWith(color: muted),
            ),
          ],
        ),
      ),
    );
  }
}
