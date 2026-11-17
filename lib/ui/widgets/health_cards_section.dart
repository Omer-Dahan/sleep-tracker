import 'package:flutter/material.dart';

import '../../core/health_card_selection.dart' as selection;
import '../../core/health_cards.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';

/// Shows the single most relevant sourced health tip for [night], or a
/// muted hint when there is not yet enough history to judge weekly patterns.
class HealthCardsSection extends StatelessWidget {
  const HealthCardsSection({super.key, required this.night, required this.week});

  final Night night;
  final List<Night> week;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final selected = selection.selectHealthCards(night: night, week: week);
    final card = selected.isNotEmpty && selection.hasEnoughHistory(week) ? cardFor(_cardIdFor(selected.first)) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AppStrings.todayTipsTitle,
          style: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w500, fontSize: 13, color: muted),
        ),
        const SizedBox(height: AppSpacing.md),
        if (card == null)
          Text(
            AppStrings.todayTipsInsufficient,
            style: TextStyle(fontFamily: AppFonts.body, fontSize: 15, color: muted),
          )
        else
          _TipContent(card: card),
      ],
    );
  }
}

HealthCardId _cardIdFor(selection.HealthCard card) => switch (card) {
      selection.HealthCard.fixedWakeTime => HealthCardId.fixedWakeTime,
      selection.HealthCard.eveningAnchor => HealthCardId.eveningAnchor,
      selection.HealthCard.caffeineCutoff => HealthCardId.caffeineCutoff,
      selection.HealthCard.eveningLight => HealthCardId.eveningLight,
      selection.HealthCard.keepRhythm => HealthCardId.keepRhythm,
      selection.HealthCard.napLength => HealthCardId.napLength,
      selection.HealthCard.roomTemperature => HealthCardId.roomTemperature,
      selection.HealthCard.alcohol => HealthCardId.alcohol,
      selection.HealthCard.screens => HealthCardId.screens,
      selection.HealthCard.exerciseTiming => HealthCardId.exerciseTiming,
    };

class _TipContent extends StatelessWidget {
  const _TipContent({required this.card});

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
    final ink = Theme.of(context).colorScheme.onSurface;
    final muted = ink.withValues(alpha: 0.6);

    return Semantics(
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_title, style: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w700, fontSize: 17, color: ink)),
          const SizedBox(height: AppSpacing.sm),
          Text(_body, style: TextStyle(fontFamily: AppFonts.body, fontSize: 15, height: 1.55, color: ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _action,
            style: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w600, fontSize: 15, height: 1.55, color: ink),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            AppStrings.todayTipsSourcePrefix + card.sourceLine,
            style: TextStyle(fontFamily: AppFonts.body, fontSize: 12, color: muted),
          ),
        ],
      ),
    );
  }
}
