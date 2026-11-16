/// Identifiers for the curated, sourced health cards shown under Today data.
enum HealthCardId {
  fixedWakeTime,
  eveningAnchor,
  caffeineCutoff,
  eveningLight,
  keepRhythm,
  napLength,
  roomTemperature,
  alcohol,
  screens,
  exerciseTiming,
}

/// The night pattern that surfaces a given card.
enum HealthCardTrigger {
  shortNight,
  unstableBedtime,
  manyAwakenings,
  steady,
  chronicShortNights,
  frequentAwakeningsHistory,
  unstableBedtimeWithAwakenings,
  severeAwakenings,
}

class HealthCard {
  const HealthCard({required this.id, required this.trigger, required this.sourceLine});

  final HealthCardId id;
  final HealthCardTrigger trigger;

  /// The visible citation. Holds no Hebrew copy; copy is supplied elsewhere.
  final String sourceLine;
}

/// Each card states one published finding and asks for exactly one action;
/// no diagnosis, no treatment language. Do not add cards or claims beyond this list.
const List<HealthCard> healthCards = [
  HealthCard(
    id: HealthCardId.fixedWakeTime,
    trigger: HealthCardTrigger.shortNight,
    sourceLine: 'Watson et al., Sleep 2015 (AASM/SRS consensus) · AASM, Healthy Sleep Habits',
  ),
  HealthCard(
    id: HealthCardId.eveningAnchor,
    trigger: HealthCardTrigger.unstableBedtime,
    sourceLine: 'Phillips et al., Scientific Reports 2017 · AASM, Healthy Sleep Habits',
  ),
  HealthCard(
    id: HealthCardId.caffeineCutoff,
    trigger: HealthCardTrigger.manyAwakenings,
    sourceLine: 'Drake et al., J Clin Sleep Med 2013',
  ),
  HealthCard(
    id: HealthCardId.eveningLight,
    trigger: HealthCardTrigger.manyAwakenings,
    sourceLine: 'Chang et al., PNAS 2015',
  ),
  HealthCard(
    id: HealthCardId.keepRhythm,
    trigger: HealthCardTrigger.steady,
    sourceLine: 'Hirshkowitz et al., Sleep Health 2015 (NSF)',
  ),
  HealthCard(
    id: HealthCardId.napLength,
    trigger: HealthCardTrigger.chronicShortNights,
    sourceLine: 'Milner & Cote, J Sleep Res 2009 · AASM, Healthy Sleep Habits',
  ),
  HealthCard(
    id: HealthCardId.roomTemperature,
    trigger: HealthCardTrigger.frequentAwakeningsHistory,
    sourceLine: 'Okamoto-Mizuno & Mizuno, J Physiol Anthropol 2012',
  ),
  HealthCard(
    id: HealthCardId.alcohol,
    trigger: HealthCardTrigger.unstableBedtimeWithAwakenings,
    sourceLine: 'Ebrahim et al., Alcohol Clin Exp Res 2013',
  ),
  HealthCard(
    id: HealthCardId.screens,
    trigger: HealthCardTrigger.severeAwakenings,
    sourceLine: 'Exelmans & Van den Bulck, J Sleep Res 2016',
  ),
  HealthCard(
    id: HealthCardId.exerciseTiming,
    trigger: HealthCardTrigger.severeAwakenings,
    sourceLine: 'Stutz et al., Sports Medicine 2019',
  ),
];

HealthCard cardFor(HealthCardId id) {
  return healthCards.firstWhere((card) => card.id == id);
}
