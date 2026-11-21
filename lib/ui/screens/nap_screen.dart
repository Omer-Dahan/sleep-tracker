import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/error_log.dart';
import '../../core/nap.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';

const _napLastMinutesKey = 'nap_last_minutes';
const _napPresets = [20, 30, 45, 90];

/// Keeps every [Nap] in memory, for the seeded demo build and for tests
/// that build [NapScreen] (or the whole app shell) without a real database.
class InMemoryNapRepository extends NapRepository {
  final List<Nap> _naps = [];
  int _nextId = 1;

  @override
  Future<Nap> startNap({
    required DateTime start,
    required int plannedMinutes,
    required DateTime ringAt,
    String? presetName,
  }) async {
    final nap = Nap(
      id: _nextId++,
      sleepDate: sleepDateKey(start),
      startUtc: start.toUtc(),
      plannedMinutes: plannedMinutes,
      ringUtc: ringAt.toUtc(),
      status: NapStatus.running,
      presetName: presetName,
      createdAt: DateTime.now().toUtc(),
    );
    _naps.add(nap);
    return nap;
  }

  @override
  Future<Nap> completeNap(int id, DateTime endedAt) =>
      _closeNap(id, endedAt, NapStatus.completed);

  @override
  Future<Nap> cancelNap(int id, DateTime endedAt) =>
      _closeNap(id, endedAt, NapStatus.cancelled);

  Future<Nap> _closeNap(int id, DateTime endedAt, NapStatus status) async {
    final index = _naps.indexWhere((n) => n.id == id);
    if (index < 0) throw StateError('Nap $id no longer exists');
    final updated = _naps[index].copyWith(status: status, endedUtc: endedAt.toUtc());
    _naps[index] = updated;
    return updated;
  }

  @override
  Future<Nap?> runningNap() async {
    for (final nap in _naps.reversed) {
      if (nap.status == NapStatus.running) return nap;
    }
    return null;
  }

  @override
  Future<List<Nap>> napsOn(DateTime day) async {
    final key = sleepDateKey(day);
    return _naps.where((n) => n.sleepDate == key).toList()
      ..sort((a, b) => a.startUtc.compareTo(b.startUtc));
  }

  @override
  Future<List<Nap>> recentNaps({int limit = 20}) async {
    final ordered = [..._naps]..sort((a, b) => b.startUtc.compareTo(a.startUtc));
    return ordered.take(limit).toList();
  }

  @override
  Future<List<Nap>> pendingNapThatDied({DateTime? now}) async {
    final cutoff = (now ?? DateTime.now()).toUtc().subtract(napDeadAfter);
    final stale = <Nap>[];
    for (var i = 0; i < _naps.length; i++) {
      final nap = _naps[i];
      if (nap.status == NapStatus.running && nap.ringUtc.isBefore(cutoff)) {
        final closed = nap.copyWith(status: NapStatus.completed, endedUtc: nap.ringUtc);
        _naps[i] = closed;
        stale.add(closed);
      }
    }
    return stale;
  }
}

/// The nap timer tab: picking a duration and starting a nap while idle,
/// then counting down while one is running. Native alarm calls go through
/// `sheket/nap_timer` (`armNapTimer`, `cancelNapTimer`, `napTimerState`),
/// each capped at [_timeout] so a stuck native side can't hang the screen.
class NapScreen extends StatefulWidget {
  const NapScreen({super.key, required this.repository, this.now = DateTime.now});

  final NapRepository repository;
  final DateTime Function() now;

  @override
  State<NapScreen> createState() => _NapScreenState();
}

class _NapScreenState extends State<NapScreen> {
  static const _channel = MethodChannel('sheket/nap_timer');
  static const _timeout = Duration(seconds: 4);

  bool _loading = true;
  int _minutes = _napPresets.first;
  Nap? _running;
  DateTime? _ringOverride;
  List<Nap> _recent = const [];
  String? _armError;
  bool _busy = false;
  Timer? _ticker;
  DateTime _clockNow = DateTime.now();

  DateTime get _effectiveRing => _ringOverride ?? _running!.ringUtc;

  @override
  void initState() {
    super.initState();
    _clockNow = widget.now();
    _load();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt(_napLastMinutesKey);
    await widget.repository.pendingNapThatDied(now: widget.now());
    final running = await widget.repository.runningNap();
    final recent = await widget.repository.recentNaps(limit: 5);
    if (!mounted) return;
    setState(() {
      if (saved != null && _napPresets.contains(saved)) _minutes = saved;
      _running = running;
      _recent = recent;
      _loading = false;
    });
    if (running != null) _startTicker();
  }

  void _startTicker() {
    _ticker?.cancel();
    _clockNow = widget.now();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _clockNow = widget.now());
    });
  }

  Future<Map<String, dynamic>> _call(
    String method, [
    Map<String, Object>? args,
  ]) async =>
      await _channel.invokeMapMethod<String, dynamic>(method, args).timeout(_timeout) ??
      {};

  String? _armErrorMessage(String? reason) => switch (reason) {
    'full_screen_denied' => AppStrings.napArmFullScreenDenied,
    'exact_alarm_denied' => AppStrings.napArmExactAlarmDenied,
    _ => AppStrings.napArmUnavailable,
  };

  Future<void> _selectPreset(int minutes) async {
    setState(() => _minutes = minutes);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_napLastMinutesKey, minutes);
  }

  Future<void> _start() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _armError = null;
    });
    final start = widget.now();
    final ring = start.add(Duration(minutes: _minutes));
    try {
      final result = await _call('armNapTimer', {
        'minutes': _minutes,
        'ringAt': ring.millisecondsSinceEpoch,
      });
      if (result['armed'] != true) {
        ErrorLog.instance.trace('nap.arm_failed', 'reason=${result['reason']}');
        if (!mounted) return;
        setState(() {
          _busy = false;
          _armError = _armErrorMessage(result['reason'] as String?);
        });
        return;
      }
    } on TimeoutException {
      ErrorLog.instance.trace('nap.arm_failed', 'reason=timeout');
      if (mounted) {
        setState(() {
          _busy = false;
          _armError = AppStrings.napArmUnavailable;
        });
      }
      return;
    } on PlatformException catch (error) {
      ErrorLog.instance.trace('nap.arm_failed', 'reason=${error.code}');
      if (mounted) {
        setState(() {
          _busy = false;
          _armError = AppStrings.napArmUnavailable;
        });
      }
      return;
    } on MissingPluginException {
      ErrorLog.instance.trace('nap.arm_failed', 'reason=missing_plugin');
      if (mounted) {
        setState(() {
          _busy = false;
          _armError = AppStrings.napArmUnavailable;
        });
      }
      return;
    }
    final nap = await widget.repository.startNap(
      start: start,
      plannedMinutes: _minutes,
      ringAt: ring,
    );
    ErrorLog.instance.trace('nap.start', 'minutes=$_minutes');
    if (!mounted) return;
    setState(() {
      _running = nap;
      _ringOverride = null;
      _busy = false;
    });
    _startTicker();
  }

  Future<void> _addFiveMinutes() async {
    if (_running == null || _busy) return;
    setState(() => _busy = true);
    final newRing = _effectiveRing.add(const Duration(minutes: 5));
    try {
      final result = await _call('armNapTimer', {
        'minutes': newRing.difference(widget.now()).inMinutes,
        'ringAt': newRing.millisecondsSinceEpoch,
      });
      final armed = result['armed'] == true;
      ErrorLog.instance.trace(
        'nap.extend',
        armed ? 'minutes=5 result=armed' : 'minutes=5 result=${result['reason']}',
      );
      if (!mounted) return;
      if (!armed) {
        setState(() {
          _busy = false;
          _armError = _armErrorMessage(result['reason'] as String?);
        });
        return;
      }
      setState(() {
        _ringOverride = newRing;
        _busy = false;
      });
    } catch (_) {
      ErrorLog.instance.trace('nap.extend', 'minutes=5 result=error');
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmCancel() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text(AppStrings.napCancelConfirmTitle),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text(AppStrings.napCancelConfirmDismiss),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text(AppStrings.napCancelButton),
          ),
        ],
      ),
    );
    if (confirmed == true) await _cancel();
  }

  Future<void> _cancel() async {
    final running = _running;
    if (running == null || running.id == null) return;
    setState(() => _busy = true);
    try {
      await _call('cancelNapTimer');
    } catch (_) {
      // The local row is cancelled regardless; a stuck native cancel is
      // traced but must not block the user from ending their nap.
      ErrorLog.instance.trace('nap.cancel', 'native_call_failed');
    }
    final endedAt = widget.now();
    await widget.repository.cancelNap(running.id!, endedAt);
    final recent = await widget.repository.recentNaps(limit: 5);
    ErrorLog.instance.trace('nap.cancel', 'minutes=${running.plannedMinutes}');
    _ticker?.cancel();
    _ticker = null;
    if (!mounted) return;
    setState(() {
      _running = null;
      _ringOverride = null;
      _recent = recent;
      _busy = false;
      _armError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.xl, AppSpacing.lg, AppSpacing.xl, AppSpacing.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_running case final running?)
                _RunningView(
                  nap: running,
                  ringAt: _effectiveRing,
                  now: _clockNow,
                  busy: _busy,
                  armError: _armError,
                  onAddFive: _addFiveMinutes,
                  onCancel: _confirmCancel,
                )
              else
                _IdleView(
                  minutes: _minutes,
                  now: widget.now(),
                  busy: _busy,
                  armError: _armError,
                  onSelectPreset: _selectPreset,
                  onStart: _start,
                ),
              const SizedBox(height: AppSpacing.xxl),
              Divider(height: 1, thickness: 1, color: Theme.of(context).dividerColor),
              const SizedBox(height: AppSpacing.lg),
              Text(AppStrings.napRecentTitle, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: AppSpacing.sm),
              _RecentNaps(naps: _recent, now: widget.now()),
            ],
          ),
        ),
      ),
    );
  }
}

class _IdleView extends StatelessWidget {
  const _IdleView({
    required this.minutes,
    required this.now,
    required this.busy,
    required this.armError,
    required this.onSelectPreset,
    required this.onStart,
  });

  final int minutes;
  final DateTime now;
  final bool busy;
  final String? armError;
  final ValueChanged<int> onSelectPreset;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final wake = now.add(Duration(minutes: minutes));
    return Column(
      children: [
        Text(
          '$minutes',
          textAlign: TextAlign.center,
          style: textTheme.displayLarge?.copyWith(
            fontSize: 64,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(AppStrings.napMinutesLabel, textAlign: TextAlign.center, style: textTheme.bodyMedium?.copyWith(color: muted)),
        const SizedBox(height: AppSpacing.sm),
        Text(
          AppStrings.napWakeUntil(_formatTime(wake)),
          textAlign: TextAlign.center,
          style: textTheme.bodyLarge?.copyWith(color: muted),
        ),
        const SizedBox(height: AppSpacing.xl),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.sm,
          children: [
            for (final preset in _napPresets)
              ChoiceChip(
                label: Text('$preset'),
                selected: minutes == preset,
                onSelected: (_) => onSelectPreset(preset),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xl),
        if (armError case final error?) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              textAlign: TextAlign.center,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        FilledButton(
          onPressed: busy ? null : onStart,
          child: const Text(AppStrings.napStartButton),
        ),
        const SizedBox(height: AppSpacing.md),
        OutlinedButton(
          onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text(AppStrings.napEditRemindersComingSoon)),
          ),
          child: const Text(AppStrings.napEditRemindersButton),
        ),
      ],
    );
  }
}

class _RunningView extends StatelessWidget {
  const _RunningView({
    required this.nap,
    required this.ringAt,
    required this.now,
    required this.busy,
    required this.armError,
    required this.onAddFive,
    required this.onCancel,
  });

  final Nap nap;
  final DateTime ringAt;
  final DateTime now;
  final bool busy;
  final String? armError;
  final VoidCallback onAddFive;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final remaining = ringAt.toLocal().difference(now.toLocal());
    final clamped = remaining.isNegative ? Duration.zero : remaining;
    final minutes = clamped.inMinutes;
    final seconds = clamped.inSeconds.remainder(60);
    return Column(
      children: [
        Text(
          '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}',
          textAlign: TextAlign.center,
          style: textTheme.displayLarge?.copyWith(
            fontSize: 64,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          AppStrings.napRunningSummary(_formatTime(ringAt.toLocal()), nap.plannedMinutes),
          textAlign: TextAlign.center,
          style: textTheme.bodyLarge?.copyWith(color: muted),
        ),
        const SizedBox(height: AppSpacing.xl),
        if (armError case final error?) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              textAlign: TextAlign.center,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            OutlinedButton(
              onPressed: busy ? null : onAddFive,
              child: const Text(AppStrings.napAddFiveMinutes),
            ),
            const SizedBox(width: AppSpacing.md),
            FilledButton(
              onPressed: busy ? null : onCancel,
              child: const Text(AppStrings.napCancelButton),
            ),
          ],
        ),
      ],
    );
  }
}

class _RecentNaps extends StatelessWidget {
  const _RecentNaps({required this.naps, required this.now});

  final List<Nap> naps;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    if (naps.isEmpty) return const SizedBox.shrink();
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    return Column(
      children: [
        for (final nap in naps)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
            child: Row(
              children: [
                Text(_relativeDay(nap.startUtc.toLocal(), now.toLocal())),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    '${nap.duration.inMinutes} ${AppStrings.napMinutesLabel}',
                    style: TextStyle(color: muted),
                  ),
                ),
                Text(_statusWord(nap.status)),
              ],
            ),
          ),
      ],
    );
  }
}

String _statusWord(NapStatus status) => switch (status) {
  NapStatus.running => AppStrings.napStatusRunning,
  NapStatus.completed => AppStrings.napStatusCompleted,
  NapStatus.cancelled => AppStrings.napStatusCancelled,
};

String _relativeDay(DateTime local, DateTime nowLocal) {
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
  final delta = today.difference(day).inDays;
  if (delta == 0) return AppStrings.napRelativeToday;
  if (delta == 1) return AppStrings.napRelativeYesterday;
  return '${local.day.toString().padLeft(2, '0')}/${local.month.toString().padLeft(2, '0')}';
}

String _formatTime(DateTime local) =>
    '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
