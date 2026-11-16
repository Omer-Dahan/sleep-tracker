/// Identifiers for the curated, sourced health cards shown under Today data.
enum HealthCardId { fixedWakeTime, eveningAnchor, caffeineCutoff, eveningLight, keepRhythm }

/// The night pattern that surfaces a given card.
enum HealthCardTrigger { shortNight, unstableBedtime, manyAwakenings, steady }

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
];

HealthCard cardFor(HealthCardId id) {
  return healthCards.firstWhere((card) => card.id == id);
}
