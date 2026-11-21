/// How a stored [Nap] ended, or that it is still in progress.
enum NapStatus { running, completed, cancelled }

/// A single nap timer, persisted as its own row and never merged into a
/// [Night](the main sleep record).
class Nap {
  const Nap({
    this.id,
    required this.sleepDate,
    required this.startUtc,
    required this.plannedMinutes,
    required this.ringUtc,
    this.endedUtc,
    required this.status,
    this.presetName,
    required this.createdAt,
  });

  final int? id;
  final String sleepDate;
  final DateTime startUtc;
  final int plannedMinutes;

  /// When the alarm was set to ring.
  final DateTime ringUtc;

  /// When the nap was acknowledged or cancelled, or null while still running.
  final DateTime? endedUtc;
  final NapStatus status;
  final String? presetName;
  final DateTime createdAt;

  /// How long the nap actually ran: until it was ended, or until it is
  /// scheduled to ring if it is still running.
  Duration get duration => (endedUtc ?? ringUtc).difference(startUtc);

  DateTime get completesAt => ringUtc;

  bool get isRunning => status == NapStatus.running;

  bool get wasCompleted => status == NapStatus.completed;

  Nap copyWith({int? id, DateTime? ringUtc, DateTime? endedUtc, NapStatus? status}) => Nap(
    id: id ?? this.id,
    sleepDate: sleepDate,
    startUtc: startUtc,
    plannedMinutes: plannedMinutes,
    ringUtc: ringUtc ?? this.ringUtc,
    endedUtc: endedUtc ?? this.endedUtc,
    status: status ?? this.status,
    presetName: presetName,
    createdAt: createdAt,
  );

  Map<String, Object?> toRow() => {
    'sleep_date': sleepDate,
    'start_utc': startUtc.toUtc().millisecondsSinceEpoch,
    'planned_minutes': plannedMinutes,
    'ring_utc': ringUtc.toUtc().millisecondsSinceEpoch,
    'ended_utc': endedUtc?.toUtc().millisecondsSinceEpoch,
    'status': status.name,
    'preset_name': presetName,
    'created_at': createdAt.toUtc().millisecondsSinceEpoch,
  };

  factory Nap.fromRow(Map<String, Object?> row) => Nap(
    id: row['id'] as int?,
    sleepDate: row['sleep_date']! as String,
    startUtc: DateTime.fromMillisecondsSinceEpoch(
      row['start_utc']! as int,
      isUtc: true,
    ),
    plannedMinutes: row['planned_minutes']! as int,
    ringUtc: DateTime.fromMillisecondsSinceEpoch(
      row['ring_utc']! as int,
      isUtc: true,
    ),
    endedUtc: row['ended_utc'] == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            row['ended_utc']! as int,
            isUtc: true,
          ),
    status: NapStatus.values.byName(row['status']! as String),
    presetName: row['preset_name'] as String?,
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      row['created_at']! as int,
      isUtc: true,
    ),
  );
}
