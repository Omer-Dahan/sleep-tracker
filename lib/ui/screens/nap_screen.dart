import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/error_log.dart';
import '../../core/nap.dart';
import '../../core/nap_alarm_channel.dart';
import '../../core/nap_presets.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';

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
  Future<Nap> updateRing(int id, DateTime ringAt) async {
    final index = _naps.indexWhere((n) => n.id == id);
    if (index < 0) throw StateError('Nap $id no longer exists');
    final updated = _naps[index].copyWith(ringUtc: ringAt.toUtc());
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

class _NapScreenState extends State<NapScreen> with WidgetsBindingObserver {
  static const _channel = MethodChannel(napAlarmChannelName);
  static const _timeout = Duration(seconds: 4);

  bool _loading = true;
  List<NapPreset> _presets = defaultNapPresets;
  int _minutes = defaultNapPresets.first.minutes;
  Nap? _running;
  DateTime? _ringOverride;
  List<Nap> _recent = const [];
  String? _armError;
  bool _busy = false;
  Timer? _ticker;
  Timer? _ringingPoll;
  DateTime _clockNow = DateTime.now();
  bool? _wasVisible;
  bool _fullScreenAllowed = true;
  bool _napLimited = false;
  bool _pendingFullScreenGrant = false;
  final Set<Timer> _callWatchdogs = {};

  DateTime get _effectiveRing => _ringOverride ?? _running!.ringUtc;

  bool get _ringing => _running != null && _isRingingAt(_clockNow);

  bool _isRingingAt(DateTime now) {
    final running = _running;
    if (running == null) return false;
    final ring = (_ringOverride ?? running.ringUtc).toLocal();
    return !ring.isAfter(now.toLocal());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _clockNow = widget.now();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // TickerMode flips when the tab's Visibility(maintainState: true)
    // ancestor shows this screen again, which app resume alone doesn't cover.
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && _wasVisible == false) _reconcileExternally();
    _wasVisible = visible;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _reconcileExternally();
      _refreshFullScreenState();
      _refreshLastMinutes();
    }
  }

  /// Picks up a duration changed from Settings while this screen was in the
  /// background, so the two never disagree without needing a restart.
  Future<void> _refreshLastMinutes() async {
    final prefs = await SharedPreferences.getInstance();
    final lastMinutes = await loadNapLastMinutes(prefs);
    if (!mounted) return;
    setState(() {
      _minutes = _presets.any((p) => p.minutes == lastMinutes)
          ? lastMinutes
          : _presets.first.minutes;
    });
  }

  /// Re-checks `fullScreenAllowed` from the native side, used both to keep
  /// the standing row current on resume and to arm immediately if the user
  /// just came back from granting it from [_showNapPermissionSheet].
  Future<void> _refreshFullScreenState() async {
    Map<String, dynamic> state;
    try {
      state = await _call('napTimerState');
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final allowed = state['fullScreenAllowed'] != false;
    final wasPending = _pendingFullScreenGrant;
    _pendingFullScreenGrant = false;
    setState(() => _fullScreenAllowed = allowed);
    if (wasPending && allowed && _running == null && !_busy) {
      await _armAndStart(grantedJustNow: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _ringingPoll?.cancel();
    for (final watchdog in _callWatchdogs) {
      watchdog.cancel();
    }
    _callWatchdogs.clear();
    super.dispose();
  }

  /// Catches up with whatever the ringing screen did while the app was
  /// away: the running nap may already be closed, snoozed, or untouched.
  Future<void> _reconcileExternally() async {
    final running = _running;
    if (running == null) return;
    await widget.repository.pendingNapThatDied(now: widget.now());
    final result = await _reconcileWithNativeState(running);
    if (!mounted) return;
    if (result == null) {
      _ticker?.cancel();
      _ticker = null;
      _ringingPoll?.cancel();
      _ringingPoll = null;
      final recent = await widget.repository.recentNaps(limit: 5);
      if (!mounted) return;
      setState(() {
        _running = null;
        _ringOverride = null;
        _napLimited = false;
        _recent = recent;
      });
      return;
    }
    setState(() {
      _running = result;
      _ringOverride = null;
    });
    _startTicker();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await loadNapLastMinutes(prefs);
    final presets = await NapPresetStore.load(prefs);
    await widget.repository.pendingNapThatDied(now: widget.now());
    var running = await widget.repository.runningNap();
    if (running != null) {
      running = await _reconcileWithNativeState(running);
    }
    final recent = await widget.repository.recentNaps(limit: 5);
    var fullScreenAllowed = true;
    try {
      final state = await _call('napTimerState');
      fullScreenAllowed = state['fullScreenAllowed'] != false;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _presets = presets;
      _minutes = presets.any((p) => p.minutes == saved) ? saved : presets.first.minutes;
      _running = running;
      _recent = recent;
      _fullScreenAllowed = fullScreenAllowed;
      _loading = false;
    });
    if (running != null) _startTicker();
  }

  Future<void> _editPresets() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final updated = await showModalBottomSheet<List<NapPreset>>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      elevation: 0,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => _EditPresetsSheet(prefs: prefs, initial: _presets),
    );
    if (updated == null || !mounted) return;
    setState(() {
      _presets = updated;
      if (!updated.any((p) => p.minutes == _minutes)) {
        _minutes = updated.first.minutes;
      }
    });
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = null;
    _ringingPoll?.cancel();
    _ringingPoll = null;
    _clockNow = widget.now();
    if (_isRingingAt(_clockNow)) {
      _enterRinging();
      return;
    }
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final now = widget.now();
      setState(() => _clockNow = now);
      if (_isRingingAt(now)) {
        _ticker?.cancel();
        _ticker = null;
        _enterRinging();
      }
    });
  }

  /// Entered once the countdown hits zero: shows the ringing state and
  /// polls the native side every five seconds until it is resolved.
  void _enterRinging() {
    _ringingPoll?.cancel();
    _pollRinging();
    _ringingPoll = Timer.periodic(const Duration(seconds: 5), (_) => _pollRinging());
  }

  Future<void> _pollRinging() async {
    final running = _running;
    if (running == null) {
      _ringingPoll?.cancel();
      _ringingPoll = null;
      return;
    }
    final result = await _reconcileWithNativeState(running);
    if (!mounted) return;
    if (result == null) {
      _ringingPoll?.cancel();
      _ringingPoll = null;
      final recent = await widget.repository.recentNaps(limit: 5);
      if (!mounted) return;
      setState(() {
        _running = null;
        _ringOverride = null;
        _napLimited = false;
        _recent = recent;
      });
      return;
    }
    if (result.ringUtc != running.ringUtc) {
      _ringingPoll?.cancel();
      _ringingPoll = null;
      setState(() {
        _running = result;
        _ringOverride = null;
      });
      _startTicker();
    }
  }

  /// Catches up a `running` nap with what the ringing screen did natively
  /// while the app was away: ended it, snoozed it, or had it cancelled.
  Future<Nap?> _reconcileWithNativeState(Nap running) async {
    final Map<String, dynamic> state;
    try {
      state = await _call('napTimerState');
    } catch (_) {
      return running;
    }
    final id = running.id;
    if (id == null) return running;
    // Guards against double-closing a nap a previous reconcile already
    // closed (e.g. the app-resume path and a ringing poll racing).
    final stillRunning = await widget.repository.runningNap();
    if (stillRunning == null || stillRunning.id != id) return stillRunning;
    if (state['cancelled'] == true) {
      await widget.repository.cancelNap(id, widget.now());
      return null;
    }
    final endedUtcMs = state['endedUtc'] as int?;
    if (state['dismissed'] == true && endedUtcMs != null) {
      await widget.repository.completeNap(
        id,
        DateTime.fromMillisecondsSinceEpoch(endedUtcMs, isUtc: true),
      );
      return null;
    }
    final ringUtcMs = state['ringUtc'] as int?;
    if (state['snoozed'] == true && ringUtcMs != null) {
      return widget.repository.updateRing(
        id,
        DateTime.fromMillisecondsSinceEpoch(ringUtcMs, isUtc: true),
      );
    }
    return running;
  }

  /// Caps every native call at [_timeout] with a watchdog [Timer] that is
  /// tracked in [_callWatchdogs] and force-cancelled on [dispose]. A plain
  /// `Future.timeout` leaves its own Timer running until it actually fires,
  /// which trips Flutter test's "pending timer" check if the widget is
  /// disposed first (e.g. in a test that never mocks this channel at all).
  Future<Map<String, dynamic>> _call(
    String method, [
    Map<String, Object>? args,
  ]) {
    final completer = Completer<Map<String, dynamic>>();
    late final Timer watchdog;
    watchdog = Timer(_timeout, () {
      _callWatchdogs.remove(watchdog);
      if (!completer.isCompleted) {
        completer.completeError(TimeoutException('$method timed out'));
      }
    });
    _callWatchdogs.add(watchdog);
    _channel.invokeMapMethod<String, dynamic>(method, args).then(
      (value) {
        watchdog.cancel();
        _callWatchdogs.remove(watchdog);
        if (!completer.isCompleted) completer.complete(value ?? {});
      },
      onError: (Object error, StackTrace stack) {
        watchdog.cancel();
        _callWatchdogs.remove(watchdog);
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
    );
    return completer.future;
  }

  String _armErrorMessage(String? reason) => switch (reason) {
    'full_screen_denied' => AppStrings.napArmFullScreenDenied,
    'exact_alarm_denied' => AppStrings.napArmExactAlarmDenied,
    'notifications_disabled' => AppStrings.napArmNotificationsDisabled,
    'foreground_required' => AppStrings.napArmForegroundRequired,
    null => AppStrings.napArmUnavailable,
    _ => AppStrings.napArmUnknownReason(reason),
  };

  Future<void> _selectPreset(int minutes) async {
    setState(() => _minutes = minutes);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(napLastMinutesKey, minutes);
  }

  Future<void> _start() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _armError = null;
    });
    var allowed = _fullScreenAllowed;
    try {
      final state = await _call('napTimerState');
      allowed = state['fullScreenAllowed'] != false;
    } catch (_) {}
    if (!mounted) return;
    setState(() => _fullScreenAllowed = allowed);
    if (!allowed) {
      final opened = await _showNapPermissionSheet(
        title: AppStrings.napPermissionSheetFullScreenTitle,
        body: AppStrings.napPermissionSheetFullScreenBody,
        settingsMethod: 'openFullScreenIntentSettings',
      );
      if (!mounted) return;
      if (opened) {
        _pendingFullScreenGrant = true;
        setState(() => _busy = false);
        return;
      }
    }
    await _armAndStart();
  }

  /// Opens a small sheet before anything is armed, explaining why the
  /// permission in [settingsMethod] matters and offering to fix it. Returns
  /// whether the user tapped through to settings.
  Future<bool> _showNapPermissionSheet({
    required String title,
    required String body,
    required String settingsMethod,
  }) async {
    final opened = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (context) => _NapPermissionSheet(title: title, body: body),
    );
    if (opened != true) return false;
    try {
      await _call(settingsMethod);
    } catch (_) {}
    return true;
  }

  /// Arms the native alarm and, once armed (even if [limited]), starts the
  /// local nap row. Only a genuinely broken scheduling path still refuses.
  Future<void> _armAndStart({bool grantedJustNow = false}) async {
    setState(() => _busy = true);
    final start = widget.now();
    final ring = start.add(Duration(minutes: _minutes));
    Map<String, dynamic> result;
    try {
      result = await _call('armNapTimer', {
        'minutes': _minutes,
        'ringAt': ring.millisecondsSinceEpoch,
      });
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
          _armError = _armErrorMessage(error.code);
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
    if (result['armed'] != true) {
      final reason = result['reason'] as String?;
      ErrorLog.instance.trace('nap.arm_failed', 'reason=$reason');
      if (!mounted) return;
      setState(() {
        _busy = false;
        _armError = _armErrorMessage(reason);
      });
      if (reason == 'exact_alarm_denied' || reason == 'notifications_disabled') {
        await _showNapPermissionSheet(
          title: reason == 'exact_alarm_denied'
              ? AppStrings.napPermissionSheetExactAlarmTitle
              : AppStrings.napPermissionSheetNotificationsTitle,
          body: reason == 'exact_alarm_denied'
              ? AppStrings.napPermissionSheetExactAlarmBody
              : AppStrings.napPermissionSheetNotificationsBody,
          settingsMethod: reason == 'exact_alarm_denied'
              ? 'openExactAlarmSettings'
              : 'openNotificationSettings',
        );
      }
      return;
    }
    final limited = result['limited'] == true;
    if (limited) ErrorLog.instance.trace('nap.arm_limited', 'minutes=$_minutes');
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
      _napLimited = limited;
      _fullScreenAllowed = !limited;
      _armError = null;
    });
    if (grantedJustNow && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(AppStrings.napFullScreenGrantedArmed)),
      );
    }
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
    _ringingPoll?.cancel();
    _ringingPoll = null;
    if (!mounted) return;
    setState(() {
      _running = null;
      _ringOverride = null;
      _napLimited = false;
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
                  ringing: _ringing,
                  busy: _busy,
                  armError: _armError,
                  limited: _napLimited,
                  onAddFive: _addFiveMinutes,
                  onCancel: _confirmCancel,
                  onTapRinging: _pollRinging,
                )
              else
                _IdleView(
                  presets: _presets,
                  minutes: _minutes,
                  now: widget.now(),
                  busy: _busy,
                  armError: _armError,
                  fullScreenAllowed: _fullScreenAllowed,
                  onSelectPreset: _selectPreset,
                  onStart: _start,
                  onOpenFullScreenSettings: () => _call('openFullScreenIntentSettings'),
                  onEditPresets: _editPresets,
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
    required this.presets,
    required this.minutes,
    required this.now,
    required this.busy,
    required this.armError,
    required this.fullScreenAllowed,
    required this.onSelectPreset,
    required this.onStart,
    required this.onOpenFullScreenSettings,
    required this.onEditPresets,
  });

  final List<NapPreset> presets;
  final int minutes;
  final DateTime now;
  final bool busy;
  final String? armError;
  final bool fullScreenAllowed;
  final ValueChanged<int> onSelectPreset;
  final VoidCallback onStart;
  final VoidCallback onOpenFullScreenSettings;
  final VoidCallback onEditPresets;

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
            for (final preset in presets)
              ChoiceChip(
                label: Text('${preset.minutes}'),
                selected: minutes == preset.minutes,
                onSelected: (_) => onSelectPreset(preset.minutes),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xl),
        if (!fullScreenAllowed) ...[
          _SettingsNudgeRow(
            label: AppStrings.napFullScreenMissingRow,
            actionLabel: AppStrings.napFullScreenMissingAction,
            onAction: onOpenFullScreenSettings,
          ),
          const SizedBox(height: AppSpacing.md),
        ],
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
          onPressed: onEditPresets,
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
    required this.ringing,
    required this.busy,
    required this.armError,
    required this.limited,
    required this.onAddFive,
    required this.onCancel,
    required this.onTapRinging,
  });

  final Nap nap;
  final DateTime ringAt;
  final DateTime now;
  final bool ringing;
  final bool busy;
  final String? armError;
  final bool limited;
  final VoidCallback onAddFive;
  final VoidCallback onCancel;
  final VoidCallback onTapRinging;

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
        if (ringing)
          GestureDetector(
            onTap: onTapRinging,
            child: Text(
              AppStrings.napRingingMessage,
              textAlign: TextAlign.center,
              style: textTheme.displayLarge?.copyWith(fontSize: 28),
            ),
          )
        else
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
        if (limited) ...[
          Text(
            AppStrings.napArmLimitedMessage,
            textAlign: TextAlign.center,
            style: textTheme.bodySmall?.copyWith(color: muted),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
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

/// A standing row warning that a permission the nap alarm relies on is
/// missing, with a text action that opens the matching settings screen.
/// Used on the nap tab and mirrored in Settings so the two never disagree.
class _SettingsNudgeRow extends StatelessWidget {
  const _SettingsNudgeRow({required this.label, required this.actionLabel, required this.onAction});

  final String label;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: Text(label, textAlign: TextAlign.center, style: TextStyle(color: muted)),
        ),
        TextButton(onPressed: onAction, child: Text(actionLabel)),
      ],
    );
  }
}

/// Shown before arming when a permission the alarm relies on is missing,
/// so the user gets a chance to grant it in context instead of hitting a
/// dead end. Resolves with `true` when the user tapped through to settings.
class _NapPermissionSheet extends StatelessWidget {
  const _NapPermissionSheet({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.xl, AppSpacing.lg, AppSpacing.xl, AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: AppSpacing.sm),
            Text(body, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: AppSpacing.xl),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text(AppStrings.napPermissionSheetOpenSettings),
            ),
            const SizedBox(height: AppSpacing.md),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text(AppStrings.napPermissionSheetCancel),
            ),
          ],
        ),
      ),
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
                Text(_statusWord(nap.status), style: TextStyle(color: muted)),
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

/// The "עריכת התזכורות" sheet: a row per preset with its name and minutes,
/// a delete action per row, and a button to add a new preset. Every change
/// is validated and persisted immediately, so the sheet never holds unsaved
/// state the user could lose by dismissing it.
class _EditPresetsSheet extends StatefulWidget {
  const _EditPresetsSheet({required this.prefs, required this.initial});

  final SharedPreferences prefs;
  final List<NapPreset> initial;

  @override
  State<_EditPresetsSheet> createState() => _EditPresetsSheetState();
}

class _EditPresetsSheetState extends State<_EditPresetsSheet> {
  late List<NapPreset> _presets = [...widget.initial];
  String? _error;

  Future<void> _persist() => NapPresetStore.save(widget.prefs, _presets);

  void _reject(String message) => setState(() => _error = message);

  Future<void> _editName(int index) async {
    final controller = TextEditingController(text: _presets[index].name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text(AppStrings.napEditNameTitle),
          content: TextField(
            controller: controller,
            maxLength: napPresetMaxNameLength,
            autofocus: true,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('ביטול'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(controller.text.trim()),
              child: const Text('שמירה'),
            ),
          ],
        ),
      ),
    );
    if (name == null) return;
    if (!isValidNapPresetName(name)) {
      _reject(AppStrings.napPresetNameInvalid);
      return;
    }
    setState(() {
      _presets[index] = _presets[index].copyWith(name: name);
      _error = null;
    });
    await _persist();
  }

  Future<void> _editMinutes(int index) async {
    final minutes = await _showMinutesWheelSheet(context, initial: _presets[index].minutes);
    if (minutes == null) return;
    if (!isValidNapPresetMinutes(minutes)) {
      _reject(AppStrings.napPresetMinutesInvalid);
      return;
    }
    setState(() {
      _presets[index] = _presets[index].copyWith(minutes: minutes);
      _error = null;
    });
    await _persist();
  }

  Future<void> _delete(int index) async {
    if (_presets.length <= 1) {
      _reject(AppStrings.napPresetLastGuard);
      return;
    }
    setState(() {
      _presets.removeAt(index);
      _error = null;
    });
    await _persist();
  }

  Future<void> _add() async {
    setState(() {
      _presets = [
        ..._presets,
        const NapPreset(name: AppStrings.napNewReminderName, minutes: 20),
      ];
      _error = null;
    });
    await _persist();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(AppSpacing.xl, AppSpacing.xxl, AppSpacing.xl, AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  AppStrings.napEditRemindersButton,
                  style: theme.textTheme.titleLarge?.copyWith(fontFamily: AppFonts.heading),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              if (_error case final error?) ...[
                Semantics(
                  liveRegion: true,
                  child: Text(error, style: TextStyle(color: theme.colorScheme.error)),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              for (var i = 0; i < _presets.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                  child: Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => _editName(i),
                          child: Text(_presets[i].name, style: theme.textTheme.bodyLarge),
                        ),
                      ),
                      InkWell(
                        onTap: () => _editMinutes(i),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                          child: Text(
                            '${_presets[i].minutes} ${AppStrings.napMinutesLabel}',
                            style: TextStyle(color: muted),
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => _delete(i),
                        icon: const Icon(Icons.delete_outline),
                        tooltip: AppStrings.napDeleteReminder,
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton(
                onPressed: _add,
                child: const Text(AppStrings.napAddReminder),
              ),
              const SizedBox(height: AppSpacing.md),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(_presets),
                child: const Text(AppStrings.napDoneEditing),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<int?> _showMinutesWheelSheet(BuildContext context, {required int initial}) {
  final clamped = initial.clamp(napPresetMinMinutes, napPresetMaxMinutes);
  final initialIndex = (clamped - napPresetMinMinutes) ~/ napPresetMinuteStep;
  return showModalBottomSheet<int>(
    context: context,
    backgroundColor: Theme.of(context).colorScheme.surface,
    elevation: 0,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => _MinutesWheelSheet(initialIndex: initialIndex),
  );
}

const _minutesWheelCount =
    (napPresetMaxMinutes - napPresetMinMinutes) ~/ napPresetMinuteStep + 1;
const _minutesWheelRowHeight = 48.0;

/// A single-column wheel for picking a preset's minutes (5 to 180, step 5),
/// built the same way as the hour/minute wheel in [showTimeWheelSheet].
class _MinutesWheelSheet extends StatefulWidget {
  const _MinutesWheelSheet({required this.initialIndex});

  final int initialIndex;

  @override
  State<_MinutesWheelSheet> createState() => _MinutesWheelSheetState();
}

class _MinutesWheelSheetState extends State<_MinutesWheelSheet> {
  late final _controller = FixedExtentScrollController(initialItem: widget.initialIndex);
  late int _selected = widget.initialIndex;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.xl, AppSpacing.xxl, AppSpacing.xl, AppSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                header: true,
                child: Text(
                  AppStrings.napEditMinutesTitle,
                  style: theme.textTheme.titleLarge?.copyWith(fontFamily: AppFonts.heading),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              SizedBox(
                width: 96,
                height: _minutesWheelRowHeight * 3,
                child: ListWheelScrollView.useDelegate(
                  controller: _controller,
                  itemExtent: _minutesWheelRowHeight,
                  physics: const FixedExtentScrollPhysics(),
                  onSelectedItemChanged: (index) => setState(() => _selected = index),
                  childDelegate: ListWheelChildBuilderDelegate(
                    childCount: _minutesWheelCount,
                    builder: (context, index) {
                      final minutes = napPresetMinMinutes + index * napPresetMinuteStep;
                      final selected = index == _selected;
                      return Center(
                        child: Text(
                          '$minutes',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontFamily: AppFonts.body,
                            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                            color: selected
                                ? colors.onSurface
                                : colors.onSurface.withValues(alpha: 0.68),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('ביטול'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(
                      context,
                      napPresetMinMinutes + _selected * napPresetMinuteStep,
                    ),
                    child: const Text('אישור'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
