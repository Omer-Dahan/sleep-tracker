import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/appearance_preferences.dart';
import '../../core/clock_alarm.dart';
import '../../core/error_log.dart';
import '../../core/health_writer.dart';
import '../../core/nap_presets.dart';
import '../../core/reminder_planner.dart';
import '../../core/sensor_source.dart';
import '../../core/sleep_window_preference.dart';
import '../../core/usage_source.dart';
import '../../data/night_csv.dart';
import '../../data/night_repository.dart';
import '../strings.dart';
import '../theme/tokens.dart';
import '../widgets/press_scale.dart';
import '../widgets/time_wheel_sheet.dart';

/// What, if anything, to tell the user under the Health Connect toggle.
enum _HealthWriteStatus {
  none,
  backfilling,
  permissionDenied,
  unavailable,
  missingOrOutdated,
  noPermissionScreen,
  writeFailed,
  unexpectedError,
}

/// What, if anything, to tell the user under the sensor corroboration
/// toggle. Every value maps to a visible line in
/// [SensorCorroborationRow.subtitleFor].
enum SensorCorroborationStatus { none, unavailable, permissionDenied, requestFailed }

/// Max time to wait on a single repository write (including the seven-day
/// backfill) while toggling sensor corroboration.
const sensorRepositoryCallTimeout = Duration(seconds: 5);

/// Cap on the sensor corroboration data calls (`enableSensorCorroboration`,
/// `disableSensorCorroboration`), once any permission round trip has
/// already resolved. After this the row always leaves its busy state,
/// whichever inner call is stuck.
const sensorWatchdogTimeout = Duration(seconds: 6);

/// Cap on the permission round trip (showing the ACTIVITY_RECOGNITION
/// dialog and waiting for [SensorSource.register]) during a sensor
/// corroboration toggle-on. Longer than [sensorWatchdogTimeout] because a
/// human answering a system dialog can legitimately take much longer than
/// finishing a database write.
const sensorPermissionWatchdogTimeout = Duration(seconds: 60);

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.usageSource,
    required this.nightRepository,
    this.napRepository,
    required this.sensorSource,
    this.appearance,
    this.clockAlarm,
    this.onAppearanceChanged,
    this.permissionWatchdogTimeout = sensorPermissionWatchdogTimeout,
  });

  final UsageSource usageSource;
  final NightRepository nightRepository;

  /// Null only in older call sites that haven't been updated yet; the CSV
  /// export then just omits the naps block instead of crashing.
  final NapRepository? napRepository;
  final SensorSource sensorSource;
  final AppearancePreferences? appearance;
  final ClockAlarm? clockAlarm;
  final ValueChanged<Enum>? onAppearanceChanged;

  /// Override point for tests: shortens the permission-phase cap so a
  /// hung permission round trip doesn't need a real 60-second wait.
  final Duration permissionWatchdogTimeout;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  bool? _permissionGranted;
  bool _healthWriteEnabled = false;
  _HealthWriteStatus _healthWriteStatus = _HealthWriteStatus.none;
  bool _healthWriteBusy = false;
  ReminderPlanner? _planner;
  SharedPreferences? _prefs;
  SleepWindowPreference? _sleepWindow;
  TimeOfDay? _sleepStart;
  TimeOfDay? _sleepEnd;
  String? _sleepWindowError;
  final _reminderEnabled = <ReminderKind, bool>{};
  final _reminderStatuses = <ReminderKind, ReminderStatus>{};
  bool _updatingReminders = false;
  bool _sendingTestNotification = false;
  TestNotificationResult? _testNotificationResult;
  bool _exporting = false;
  bool _exportingLog = false;
  bool _sensorCorroborationEnabled = false;
  bool _sensorCorroborationBusy = false;
  SensorCorroborationStatus _sensorCorroborationStatus = SensorCorroborationStatus.none;
  String? _sensorCorroborationFailureReason;

  /// Bumped on every toggle attempt and when the watchdog gives up on one,
  /// so a stuck attempt that finishes late can't overwrite newer state.
  int _sensorCorroborationAttempt = 0;
  Timer? _sensorCorroborationWatchdog;
  String _appVersion = '1.0.0';
  Map<Object?, Object?>? _healthDiagnostics;
  String? _notificationStateHeader;
  final _reminderDecisions = <int, ReminderDecision?>{};
  static const _diagnosticsChannel = MethodChannel('sheket/diagnostics');

  static const _napTimerChannel = MethodChannel('sheket/nap_timer');
  static const _napTestTimeout = Duration(seconds: 4);
  static const _napEscalatingSoundKey = 'nap_escalating_sound';
  int _napDefaultMinutes = defaultNapPresets[1].minutes;
  bool _napEscalatingSound = true;
  bool _napTestBusy = false;
  String? _napTestResultMessage;
  bool? _napTestFullScreenAllowed;
  Timer? _napTestWatchdog;
  int _napTestAttempt = 0;
  bool _napFullScreenAllowed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkPermission();
    _initReminderPlanner();
    // Read-only: never touches Health Connect itself, so app launch (which
    // mounts this screen immediately) can never be affected by a missing or
    // broken Health Connect.
    _checkHealthWriteState();
    _loadAppVersion();
    _loadSensorCorroborationState();
    _loadNapPreferences();
    _checkNapFullScreenState();
    _loadNotificationStateHeader();
    _loadReminderDecisions();
  }

  Future<void> _loadNotificationStateHeader() async {
    final header = await ErrorLog.instance.diagnosticsHeader();
    if (mounted) {
      setState(() => _notificationStateHeader = header);
    }
  }

  /// Reads the last scheduling decision for every reminder in
  /// [ReminderPlanner.decisionNotificationIds] fresh from disk, so the
  /// "מצב ההתראות" rows never show a stale decision or "עודכן" time.
  Future<void> _loadReminderDecisions() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final decisions = {
      for (final id in ReminderPlanner.decisionNotificationIds)
        id: ReminderPlanner.readDecision(prefs, id),
    };
    if (mounted) setState(() => _reminderDecisions.addAll(decisions));
  }

  /// Mirrors the nap tab's standing row: checked on launch and again on
  /// every resume so the two places never disagree about the permission.
  Future<void> _checkNapFullScreenState() async {
    Map<Object?, Object?> state;
    try {
      state = await _napTimerChannel.invokeMapMethod<String, dynamic>('napTimerState') ?? {};
    } catch (_) {
      return;
    }
    if (mounted) setState(() => _napFullScreenAllowed = state['fullScreenAllowed'] != false);
  }

  Future<void> _openNapFullScreenSettings() => _napTimerChannel.invokeMethod('openFullScreenIntentSettings');

  Future<void> _loadNapPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final minutes = await loadNapLastMinutes(prefs);
    final escalating = prefs.getBool(_napEscalatingSoundKey);
    if (!mounted) return;
    setState(() {
      _napDefaultMinutes = minutes;
      if (escalating != null) _napEscalatingSound = escalating;
    });
  }

  Future<void> _pickNapDefaultMinutes() async {
    final selected = await showTimeWheelSheet(
      context,
      title: AppStrings.settingsNapDefaultDuration,
      initial: TimeOfDay(
        hour: _napDefaultMinutes ~/ 60,
        minute: _napDefaultMinutes % 60,
      ),
    );
    if (!mounted || selected == null) return;
    final minutes = (selected.hour * 60 + selected.minute).clamp(
      napPresetMinMinutes,
      napPresetMaxMinutes,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(napLastMinutesKey, minutes);
    if (mounted) setState(() => _napDefaultMinutes = minutes);
  }

  Future<void> _setNapEscalatingSound(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_napEscalatingSoundKey, value);
    if (mounted) setState(() => _napEscalatingSound = value);
  }

  /// Arms the native diagnostic alarm (`showNapAlarmNow`, fires in ~60s)
  /// and reports exactly one Hebrew sentence for the outcome. Guarded by
  /// [_napTestAttempt] the same way [_setSensorCorroborationEnabled] is: a
  /// watchdog settles the row if the native call never returns, and
  /// whichever of the two (the call or the watchdog) resolves first is the
  /// only one allowed to leave the row's busy state.
  Future<void> _testNapAlarm() async {
    if (_napTestBusy) return;
    final attempt = ++_napTestAttempt;
    setState(() {
      _napTestBusy = true;
      _napTestResultMessage = null;
    });
    _napTestWatchdog?.cancel();
    _napTestWatchdog = Timer(_napTestTimeout, () {
      if (!mounted || attempt != _napTestAttempt) return;
      _napTestAttempt++;
      setState(() {
        _napTestBusy = false;
        _napTestResultMessage = AppStrings.settingsNapTestFailure('timed out');
      });
    });
    Map<Object?, Object?> result;
    try {
      result =
          await _napTimerChannel
              .invokeMapMethod<String, dynamic>('showNapAlarmNow')
              .timeout(_napTestTimeout) ??
          {};
    } on TimeoutException {
      result = {'reason': 'timeout'};
    } on PlatformException catch (error) {
      result = {'reason': error.code};
    } on MissingPluginException {
      result = {'reason': 'missing_plugin'};
    }
    _napTestWatchdog?.cancel();
    if (!mounted || attempt != _napTestAttempt) return;
    final armed = result['armed'] == true;
    final reason = result['reason'] as String?;
    final message = armed
        ? AppStrings.settingsNapTestArmed
        : switch (reason) {
            'full_screen_denied' => AppStrings.settingsNapTestFullScreenDenied,
            'exact_alarm_denied' => AppStrings.settingsNapTestExactAlarmDenied,
            'notifications_disabled' => AppStrings.settingsNapTestNotificationsDisabled,
            _ => AppStrings.settingsNapTestFailure(reason ?? 'unknown'),
          };
    setState(() {
      _napTestBusy = false;
      _napTestFullScreenAllowed = result['fullScreenAllowed'] as bool?;
      _napTestResultMessage = message;
    });
  }

  Future<void> _loadSensorCorroborationState() async {
    final enabled = await widget.nightRepository.isSensorCorroborationEnabled();
    if (mounted) setState(() => _sensorCorroborationEnabled = enabled);
  }

  /// Turning the toggle on requests the ACTIVITY_RECOGNITION permission and,
  /// only if it's granted, registers for Sleep API updates and backfills
  /// recent nights. Turning it off clears the local flag and unregisters
  /// the Sleep API updates, so the registration doesn't keep costing
  /// battery once the feature is off.
  ///
  /// Every await below is bounded, by one of two watchdogs:
  /// [SettingsScreen.permissionWatchdogTimeout] while the permission round
  /// trip (the system dialog plus [SensorSource.register]) is in flight,
  /// and [sensorWatchdogTimeout] for the data calls afterwards. Whichever
  /// phase's inner call hangs, the row leaves its busy state with a status
  /// exactly once the active watchdog fires, and a stuck call's late result
  /// is ignored.
  Future<void> _setSensorCorroborationEnabled(bool value) async {
    final log = ErrorLog.instance;
    log.trace('sensor.tap', 'value=$value busy=$_sensorCorroborationBusy');
    if (_sensorCorroborationBusy) return;
    final attempt = ++_sensorCorroborationAttempt;
    final previous = _sensorCorroborationEnabled;

    void arm(Duration timeout, String phase) {
      _sensorCorroborationWatchdog?.cancel();
      _sensorCorroborationWatchdog = Timer(timeout, () {
        if (!mounted || attempt != _sensorCorroborationAttempt) return;
        _sensorCorroborationAttempt++;
        log.trace(
          'sensor.final',
          'attempt=$attempt phase=$phase watchdog enabled=$previous status=requestFailed reason=timed out',
        );
        setState(() {
          _sensorCorroborationEnabled = previous;
          _sensorCorroborationBusy = false;
          _sensorCorroborationStatus = SensorCorroborationStatus.requestFailed;
          _sensorCorroborationFailureReason = 'timed out';
        });
      });
    }

    arm(value ? widget.permissionWatchdogTimeout : sensorWatchdogTimeout, value ? 'permission' : 'data');
    setState(() {
      _sensorCorroborationBusy = true;
      _sensorCorroborationStatus = SensorCorroborationStatus.none;
    });

    bool enabled;
    SensorCorroborationStatus status;
    String? reason;
    try {
      if (value) {
        final outcome = await widget.sensorSource.register();
        if (attempt != _sensorCorroborationAttempt) {
          // The permission watchdog already gave up on this attempt; don't
          // start a data call or overwrite the state it already set.
          log.trace('sensor.final', 'attempt=$attempt phase=permission stale, result dropped');
          return;
        }
        final granted = outcome.code == SensorRegistrationCode.success;
        log.trace('sensor.permission', 'granted=$granted code=${outcome.code.name} message=${outcome.message}');
        if (granted) {
          arm(sensorWatchdogTimeout, 'data');
          log.trace('sensor.repo', 'enable start');
          await widget.nightRepository
              .enableSensorCorroboration(widget.sensorSource)
              .timeout(sensorRepositoryCallTimeout);
          log.trace('sensor.repo', 'enable done');
        }
        enabled = granted;
        // A native failure without a message still needs text on the line.
        reason = outcome.message ?? outcome.code.name;
        status = switch (outcome.code) {
          SensorRegistrationCode.success => SensorCorroborationStatus.none,
          SensorRegistrationCode.permissionDenied ||
          SensorRegistrationCode.cancelled => SensorCorroborationStatus.permissionDenied,
          SensorRegistrationCode.unavailable => SensorCorroborationStatus.unavailable,
          SensorRegistrationCode.requestFailed => SensorCorroborationStatus.requestFailed,
        };
      } else {
        log.trace('sensor.repo', 'disable start');
        await widget.nightRepository.disableSensorCorroboration().timeout(sensorRepositoryCallTimeout);
        // Best effort and swallows its own errors (see
        // [SensorSource.unregister]), so it can't turn this disable into a
        // failure the user sees.
        await widget.sensorSource.unregister();
        log.trace('sensor.repo', 'disable done');
        enabled = false;
        status = SensorCorroborationStatus.none;
      }
    } on TimeoutException {
      enabled = previous;
      status = SensorCorroborationStatus.requestFailed;
      reason = 'timed out';
    } catch (e) {
      enabled = previous;
      status = SensorCorroborationStatus.requestFailed;
      reason = e.toString();
    } finally {
      _sensorCorroborationWatchdog?.cancel();
    }

    if (!mounted || attempt != _sensorCorroborationAttempt) {
      log.trace('sensor.final', 'attempt=$attempt stale, result dropped');
      return;
    }
    log.trace('sensor.final', 'attempt=$attempt enabled=$enabled status=${status.name} reason=$reason');
    setState(() {
      _sensorCorroborationEnabled = enabled;
      _sensorCorroborationBusy = false;
      _sensorCorroborationStatus = status;
      _sensorCorroborationFailureReason = reason;
    });
  }

  Future<void> _loadHealthDiagnostics() async {
    final diagnostics = await HealthWriter().rawDiagnostics();
    if (diagnostics != null && mounted) {
      setState(() => _healthDiagnostics = diagnostics);
    }
  }

  Future<void> _loadAppVersion() async {
    try {
      final version = await _diagnosticsChannel.invokeMethod<String>('appVersion');
      if (version != null && mounted) {
        setState(() => _appVersion = version);
      }
    } catch (_) {
      // Keep the fallback version.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sensorCorroborationWatchdog?.cancel();
    _napTestWatchdog?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkPermission();
      _updateReminders();
      _checkHealthWriteState();
      _syncHealthWritesIfEnabled();
      _checkNapFullScreenState();
      _loadNapPreferences();
      _loadReminderDecisions();
    }
  }

  Future<void> _checkPermission() async {
    final granted = await widget.usageSource.hasPermission();
    if (mounted) setState(() => _permissionGranted = granted);
  }

  Future<void> _checkHealthWriteState() async {
    final enabled = await HealthWriter.isEnabled();
    final denied = await HealthWriter.isWriteDenied();
    if (mounted) {
      setState(() {
        _healthWriteEnabled = enabled;
        _healthWriteStatus =
            !enabled && denied ? _HealthWriteStatus.permissionDenied : _HealthWriteStatus.none;
      });
    }
  }

  /// Writes any nights recorded since the last successful sync, if the user
  /// has opted in. Only called on an app-lifecycle resume, never during
  /// initial launch, so a missing or broken Health Connect can never affect
  /// startup.
  Future<void> _syncHealthWritesIfEnabled() async {
    if (!await HealthWriter.isEnabled()) return;
    final since = await HealthWriter.lastSyncedStart();
    final nights = await widget.nightRepository.nightsSince(
      since == null ? DateTime(2000) : since.add(const Duration(milliseconds: 1)),
    );
    await HealthWriter().writeNights(nights);
  }

  /// Turning the toggle on only ever requests the permission; the switch
  /// reflects that intent, not the outcome of the (background) backfill
  /// write. Turning it off is immediate and local.
  Future<void> _setHealthWriteEnabled(bool value) async {
    if (_healthWriteBusy) return;
    if (!value) {
      await HealthWriter.setEnabled(false);
      if (mounted) {
        setState(() {
          _healthWriteEnabled = false;
          _healthWriteStatus = _HealthWriteStatus.none;
        });
      }
      return;
    }

    setState(() {
      _healthWriteBusy = true;
      _healthWriteStatus = _HealthWriteStatus.none;
    });
    final HealthWriteOutcome outcome;
    try {
      outcome = await HealthWriter().requestPermission();
    } catch (_) {
      if (mounted) {
        setState(() {
          _healthWriteEnabled = false;
          _healthWriteBusy = false;
          _healthWriteStatus = _HealthWriteStatus.unexpectedError;
        });
      }
      return;
    }
    if (!mounted) return;

    if (outcome == HealthWriteOutcome.success) {
      await HealthWriter.setEnabled(true);
      if (!mounted) return;
      setState(() {
        _healthWriteEnabled = true;
        _healthWriteBusy = false;
        _healthWriteStatus = _HealthWriteStatus.backfilling;
      });
      unawaited(_backfillHealthWrites());
      return;
    }

    setState(() {
      _healthWriteEnabled = false;
      _healthWriteBusy = false;
      _healthWriteStatus = switch (outcome) {
        HealthWriteOutcome.unavailable => _HealthWriteStatus.unavailable,
        HealthWriteOutcome.missingOrOutdated => _HealthWriteStatus.missingOrOutdated,
        HealthWriteOutcome.noPermissionScreen => _HealthWriteStatus.noPermissionScreen,
        HealthWriteOutcome.writeFailed => _HealthWriteStatus.writeFailed,
        HealthWriteOutcome.permissionDenied || HealthWriteOutcome.cancelled =>
          _HealthWriteStatus.permissionDenied,
        HealthWriteOutcome.success => _HealthWriteStatus.none,
      };
    });
  }

  /// Writes all stored nights to Health Connect in the background, once the
  /// permission has just been granted. Does not touch [_healthWriteBusy]:
  /// the switch has already settled by the time this runs.
  ///
  /// Runs unawaited from [_setHealthWriteEnabled], so a thrown error here
  /// would otherwise leave the status stuck on "backfilling" forever instead
  /// of surfacing as a failure.
  Future<void> _backfillHealthWrites() async {
    final HealthWriteOutcome outcome;
    try {
      final nights = await widget.nightRepository.nightsSince(DateTime(2000));
      outcome = await HealthWriter().writeNights(nights);
    } catch (_) {
      if (mounted) {
        setState(() => _healthWriteStatus = _HealthWriteStatus.unexpectedError);
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _healthWriteStatus =
          outcome == HealthWriteOutcome.writeFailed ? _HealthWriteStatus.writeFailed : _HealthWriteStatus.none;
    });
  }

  String? get _healthWriteStatusMessage => switch (_healthWriteStatus) {
        _HealthWriteStatus.none => null,
        _HealthWriteStatus.backfilling => AppStrings.settingsHealthWriteBackfilling,
        _HealthWriteStatus.permissionDenied => AppStrings.settingsHealthWriteDenied,
        _HealthWriteStatus.unavailable => AppStrings.settingsHealthWriteUnavailable,
        _HealthWriteStatus.missingOrOutdated => AppStrings.settingsHealthWriteMissing,
        _HealthWriteStatus.noPermissionScreen => AppStrings.settingsHealthWriteNoPermissionScreen,
        _HealthWriteStatus.writeFailed => AppStrings.settingsHealthWriteFailed,
        _HealthWriteStatus.unexpectedError => AppStrings.settingsHealthWriteUnexpectedError,
      };

  static TimeOfDay _timeOfDay(int minute) =>
      TimeOfDay(hour: minute ~/ 60, minute: minute % 60);

  static String _formatSleepTime(TimeOfDay time) =>
      '${time.hour.toString().padLeft(2, '0')}:'
      '${time.minute.toString().padLeft(2, '0')}';

  Future<void> _pickSleepTime({required bool start}) async {
    final selected = await showTimeWheelSheet(
      context,
      title: start
          ? AppStrings.settingsSleepWindowStart
          : AppStrings.settingsSleepWindowEnd,
      initial: start
          ? _sleepStart ?? const TimeOfDay(hour: 23, minute: 0)
          : _sleepEnd ?? const TimeOfDay(hour: 7, minute: 0),
    );
    if (!mounted || selected == null) return;

    final nextStart = start ? selected : _sleepStart;
    final nextEnd = start ? _sleepEnd : selected;
    if (nextStart == null || nextEnd == null) {
      setState(() {
        _sleepStart = nextStart;
        _sleepEnd = nextEnd;
        _sleepWindowError = null;
      });
      return;
    }

    final window = SleepWindowPreference(
      startMinute: nextStart.hour * 60 + nextStart.minute,
      endMinute: nextEnd.hour * 60 + nextEnd.minute,
    );
    if (!window.isValid) {
      setState(() => _sleepWindowError = AppStrings.settingsSleepWindowInvalid);
      return;
    }
    await _saveSleepWindow(window);
  }

  Future<void> _saveSleepWindow(SleepWindowPreference? window) async {
    final prefs = _prefs;
    if (prefs == null) return;
    await _updateReminders((planner) async {
      final saved = window == null
          ? await prefs.remove(SleepWindowPreference.key)
          : await window.save(prefs);
      if (mounted) {
        setState(() {
          if (saved) _showSleepWindow(window);
          _sleepWindowError = saved
              ? null
              : AppStrings.settingsSleepWindowSaveFailed;
        });
      }
      if (saved) {
        await planner.restoreEvening();
        await planner.rearmMorning();
      }
    });
  }

  void _showSleepWindow(SleepWindowPreference? window) {
    _sleepWindow = window;
    _sleepStart = window == null ? null : _timeOfDay(window.startMinute);
    _sleepEnd = window == null ? null : _timeOfDay(window.endMinute);
  }

  Widget _sleepWindowSection() {
    final canEdit = _planner != null && !_updatingReminders;
    Widget timeRow(String label, TimeOfDay? time, {required bool start}) =>
        _SettingsRow(
          label: label,
          trailing: TextButton(
            onPressed: canEdit ? () => _pickSleepTime(start: start) : null,
            child: Text(
              time == null
                  ? AppStrings.settingsSleepWindowChoose
                  : _formatSleepTime(time),
            ),
          ),
        );

    final window = _sleepWindow;
    return _SettingsSection(
      title: AppStrings.settingsSleepWindowSection,
      children: [
        timeRow(AppStrings.settingsSleepWindowStart, _sleepStart, start: true),
        timeRow(AppStrings.settingsSleepWindowEnd, _sleepEnd, start: false),
        _SettingsRow(
          label: window == null
              ? AppStrings.settingsSleepWindowAutomatic
              : AppStrings.settingsSleepWindowEffect(
                  _formatSleepTime(_timeOfDay(window.startMinute)),
                  _formatSleepTime(_timeOfDay(window.endMinute)),
                ),
          subtitle: _sleepWindowError,
          actionLabel: window == null ? null : AppStrings.settingsSleepWindowReset,
          onAction: canEdit ? () => _saveSleepWindow(null) : null,
        ),
      ],
    );
  }

  Future<void> _initReminderPlanner() async {
    final prefs = await SharedPreferences.getInstance();
    final notifications = FlutterLocalNotificationsPlugin();
    try {
      await ReminderPlanner.initialize(notifications);
    } catch (_) {
      // A failed init must not crash the app; reminders just stay unavailable this session.
    }
    final planner = ReminderPlanner(
      nightRepository: widget.nightRepository,
      notifications: notifications,
      prefs: prefs,
      usageSource: widget.usageSource,
      sensorSource: widget.sensorSource,
    );
    if (!mounted) return;
    _planner = planner;
    _prefs = prefs;
    _showSleepWindow(SleepWindowPreference.read(prefs));
    await _updateReminders();
  }

  Future<void> _updateReminders([
    Future<void> Function(ReminderPlanner)? change,
  ]) async {
    final planner = _planner;
    if (planner == null || _updatingReminders) return;
    setState(() => _updatingReminders = true);
    try {
      await _prefs?.reload();
      if (change != null) await change(planner);
    } on PlatformException catch (error) {
      ErrorLog.instance.trace('reminder.refresh_failed', error.code);
    } on MissingPluginException {
      ErrorLog.instance.trace('reminder.refresh_failed', 'missing_plugin');
    } finally {
      final statuses = {
        for (final kind in ReminderKind.values) kind: await planner.status(kind: kind),
      };
      if (mounted) {
        setState(() {
          for (final kind in ReminderKind.values) {
            _reminderEnabled[kind] = planner.enabled(kind);
          }
          _reminderStatuses.addAll(statuses);
          _updatingReminders = false;
        });
      }
    }
  }

  Future<void> _openReminderSettings(ReminderState state) async {
    try {
      await _planner?.openSystemSettings(state);
    } on PlatformException catch (error) {
      ErrorLog.instance.trace('reminder.settings_failed', error.code);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('לא ניתן לפתוח את הגדרות המכשיר.')),
        );
      }
    }
  }

  Future<void> _sendTestNotification() async {
    final planner = _planner;
    if (planner == null || _sendingTestNotification) return;
    setState(() => _sendingTestNotification = true);
    final result = await planner.showTestNotification();
    if (!mounted) return;
    setState(() {
      _sendingTestNotification = false;
      _testNotificationResult = result;
    });
  }

  Widget _reminderRow(ReminderKind kind) {
    final status = _reminderStatuses[kind];
    final (subtitle, action) = switch (status?.state) {
      null => ('בודקים את מצב התזכורת…', null),
      ReminderState.off => ('כבויה', null),
      ReminderState.scheduled =>
        (
          kind == ReminderKind.morning
              ? 'סיכום הבוקר הבא בשעה ${_clockLabel(status!.time!)}'
              : 'פעילה ומתוזמנת לשעה ${_clockLabel(status!.time!)}',
          null,
        ),
      ReminderState.unscheduled => (
        kind == ReminderKind.morning ? 'אין סיכום נוסף מתוזמן להיום' : 'אין התראה מתוזמנת כרגע',
        null,
      ),
      ReminderState.waitingForNight => (
        kind == ReminderKind.stillAwake ? 'עדיין אין שעת שינה שנלמדה' : 'עדיין לא זוהה לילה שהסתיים היום',
        null,
      ),
      ReminderState.nightExists => ('כבר זוהה לילה לתאריך הזה', null),
      ReminderState.nightStarted => ('כבר זוהתה תחילת שינה', null),
      ReminderState.usageDenied => ('חסומה: אין גישה לנתוני שימוש', null),
      ReminderState.sleepWindowTooShort => ('טווח השינה מסתיים בתוך חצי שעה', null),
      ReminderState.notificationsDisabled =>
        ('חסומה: ההתראות כבויות במכשיר', 'פתיחת הגדרות ההתראות'),
      ReminderState.exactAlarmDenied =>
        ('חסומה: אין הרשאה לתזמון מדויק', 'פתיחת הגדרות תזמון מדויק'),
      ReminderState.unavailable => ('לא ניתן לבדוק את מצב התזכורת', null),
    };
    return _SettingsRow(
      label: switch (kind) {
        ReminderKind.evening => AppStrings.settingsEveningReminder,
        ReminderKind.morning => AppStrings.settingsMorningReminder,
        ReminderKind.stillAwake => 'עוד ער',
        ReminderKind.missingNight => 'הלילה לא זוהה',
      },
      subtitle: subtitle,
      actionLabel: action,
      onAction: action == null ? null : () => _openReminderSettings(status!.state),
      trailing: thinSwitch(
        context,
        value: _reminderEnabled[kind] ?? true,
        onChanged: _planner == null || _updatingReminders
            ? null
            : (value) => _updateReminders((planner) => planner.setEnabled(kind, value)),
      ),
    );
  }

  static String _clockLabel(DateTime local) =>
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';

  Future<void> _exportCsv() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _exporting = true);
    try {
      final nights = await widget.nightRepository.nightsSince(DateTime(2000));
      final naps = await widget.napRepository?.recentNaps(limit: 100000) ?? const [];
      if (nights.isEmpty && naps.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text(AppStrings.settingsExportEmpty)));
        return;
      }

      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/sheket_nights.csv');
      await file.writeAsString('${encodeNightsCsv(nights)}\n${encodeNapsCsv(naps)}');
      await Share.shareXFiles([XFile(file.path)], text: AppStrings.settingsExportShareText);
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(const SnackBar(content: Text(AppStrings.settingsExportFailed)));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// Shares the local trace and the native error reports in one tap. Nothing
  /// leaves the device unless the owner picks a target in the share sheet.
  Future<void> _exportLog() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _exportingLog = true);
    try {
      final files = await ErrorLog.instance.exportFiles();
      await Share.shareXFiles(
        [for (final file in files) XFile(file.path)],
        text: AppStrings.settingsExportLogShareText,
      );
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(const SnackBar(content: Text(AppStrings.settingsExportLogFailed)));
      }
    } finally {
      if (mounted) setState(() => _exportingLog = false);
    }
  }

  Future<void> _pickAlarmCap(ClockAlarm alarm) async {
    final selected = await showTimeWheelSheet(
      context,
      title: 'לא אחרי',
      initial: _timeOfDay(alarm.latestMinute),
    );
    if (!mounted || selected == null) return;
    await alarm.update(latestMinute: selected.hour * 60 + selected.minute);
  }

  Widget _alarmSection(ClockAlarm alarm) {
    final editable = alarm.ready && !alarm.busy;
    return _SettingsSection(
      title: 'שעון מעורר',
      children: [
        _choiceRow<int>(
          'אורך שינה רצוי',
          alarm.sleepMinutes,
          {
            for (final minutes in ClockAlarm.targetMinutes)
              minutes: '${(minutes / 60).toStringAsFixed(1)} שעות',
          },
          editable ? (minutes) => alarm.update(sleepMinutes: minutes) : null,
        ),
        _SettingsRow(
          label: 'לא אחרי',
          trailing: TextButton(
            onPressed: editable ? () => _pickAlarmCap(alarm) : null,
            child: Text(_formatSleepTime(_timeOfDay(alarm.latestMinute))),
          ),
        ),
        _SettingsRow(
          label: 'הפעל שעון מעורר',
          subtitle: _alarmStatus(alarm),
          trailing: Semantics(
            label: 'הפעל שעון מעורר',
            child: thinSwitch(
              context,
              value: alarm.enabled,
              onChanged: editable ? (enabled) => alarm.update(enabled: enabled) : null,
            ),
          ),
          actionLabel: alarm.enabled ? 'כוון שעון מעורר עכשיו' : null,
          onAction: editable ? () => alarm.refresh(manual: true) : null,
        ),
      ],
    );
  }

  String _alarmStatus(ClockAlarm alarm) {
    if (alarm.busy || !alarm.ready && alarm.reason == null) {
      return 'בודק את השעון המעורר…';
    }
    if (!alarm.enabled) {
      return alarm.reason == null || alarm.reason == 'no_pending_alarm'
          ? 'השעון המעורר כבוי בהגדרות.'
          : 'השעון כבוי בהגדרות, אבל לא ניתן לאשר שהשעון הקודם בוטל. בדוק באפליקציית השעון.';
    }
    final time = alarm.time;
    final formatted = time == null ? null : _formatSleepTime(TimeOfDay.fromDateTime(time));
    if (formatted != null && alarm.reason == null) {
      final hours = const ['שבע', 'שמונה', 'תשע', 'עשר'][alarm.sleepMinutes ~/ 60 - 7];
      final half = alarm.sleepMinutes % 60 == 0 ? '' : ' וחצי';
      return switch (alarm.capped) {
        true => 'השעון יכוון ל-$formatted, לפי השעה שקבעת ב״לא אחרי״.',
        false => 'השעון יכוון ל-$formatted, $hours שעות$half אחרי תחילת השינה.',
        null => 'השעון כוון ל-$formatted.',
      };
    }
    return switch (alarm.reason) {
      'clock_requested' => 'נשלחה בקשה לכוון את השעון ל-$formatted. בדוק באפליקציית השעון.',
      'past' => 'השעון לא כוון כי שעת היקיצה כבר עברה.',
      'no_bedtime' => 'השעון לא כוון כי עדיין אין שעת שינה שמורה או נלמדת.',
      'night_ended' => 'השעון לא כוון כי זוהה שהלילה הסתיים.',
      'notifications_disabled' => 'השעון לא כוון כי התראות המערכת חסומות.',
      'exact_alarm_denied' => 'השעון לא כוון כי אין הרשאה לתזמון מדויק.',
      'unavailable' || 'timeout' || 'foreground_required' =>
        'לא ניתן לאשר את מצב השעון כרגע.',
      _ => 'אין שעון מתוזמן. לתזמון אוטומטי, פתח את שקט בין 20:00 ל-02:00.',
    };
  }

  String? _napTestSubtitle() {
    final lines = [
      ?_napTestResultMessage,
      if (_napTestFullScreenAllowed case final allowed?)
        AppStrings.settingsNapTestFullScreenAllowed(allowed),
    ];
    return lines.isEmpty ? null : lines.join('\n');
  }

  static String _reminderDecisionLabel(int id) => switch (id) {
        ReminderPlanner.eveningNotificationId => 'תזכורת ערב',
        ReminderPlanner.morningNotificationId => 'סיכום בוקר',
        ReminderPlanner.stillAwakeNotificationId => 'עוד ער',
        ReminderPlanner.missingNightNotificationId => 'הלילה לא זוהה',
        _ => 'התראה $id',
      };

  /// Hebrew text for a scheduling reason. Reasons this app doesn't
  /// recognize still print, verbatim, so nothing is ever silent.
  static String _decisionReasonLabel(String reason) => switch (reason) {
        'disabled' => 'התזכורת כבויה בהגדרות',
        'night_started' || 'nightStarted' => 'בוטלה כי זוהתה תחילת שינה',
        'outside_sleep_window' => 'מחוץ לטווח השינה שנקבע',
        'already_pending' => 'כבר מתוזמנת במועד זהה',
        'already_scheduled_today' => 'כבר תוזמנה היום',
        'no_night_for_unlock_day' => 'לא נמצא לילה שמור ליום הפתיחה',
        'night_not_completed' => 'הלילה שנמצא עדיין לא הסתיים',
        'covered_by_missing_check' => 'מכוסה על ידי בדיקת הלילה החסר',
        'nightExists' => 'כבר זוהה לילה לתאריך הזה',
        'unlock_day_elapsed' => 'יום הפתיחה הנבדק כבר עבר',
        'notifications_disabled' || 'notificationsDisabled' =>
          'ההתראות חסומות בהגדרות המכשיר',
        'blocked_channel' => 'ערוץ ההתראה הזה חסום',
        'usage_denied' || 'usageDenied' => 'אין הרשאת גישה לנתוני שימוש',
        'permission_not_requested' => 'ההרשאה הנדרשת לא התבקשה עדיין',
        'exactAlarmDenied' => 'אין הרשאה לתזמון מדויק',
        _ => reason,
      };

  String _decisionPrimaryLine(ReminderDecision decision) {
    final next = decision.next;
    if (next != null && (decision.reason == 'scheduled' || decision.reason == 'sent')) {
      final verb = decision.reason == 'sent' ? 'נשלח' : 'מתוזמן';
      return '$verb ל-${_clockLabel(next)}';
    }
    return _decisionReasonLabel(decision.reason);
  }

  static String _decisionRelativeLine(DateTime at) {
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 1) return 'עודכן לפני רגע';
    if (diff.inMinutes < 60) return 'עודכן לפני ${diff.inMinutes} דקות';
    if (diff.inHours < 24) return 'עודכן לפני ${diff.inHours} שעות';
    if (diff.inDays < 7) return 'עודכן לפני ${diff.inDays} ימים';
    return 'עודכן בתאריך ${at.day.toString().padLeft(2, '0')}/'
        '${at.month.toString().padLeft(2, '0')}/${at.year}';
  }

  Future<void> _copyReminderDecision(ReminderDecision decision) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: decision.rawText));
    if (mounted) {
      messenger.showSnackBar(const SnackBar(content: Text(AppStrings.settingsNotificationStateCopied)));
    }
  }

  Widget _reminderDecisionRow(int id) {
    final decision = _reminderDecisions[id];
    final subtitle = decision == null
        ? 'אין רישום עדיין'
        : '${_decisionPrimaryLine(decision)}\n${_decisionRelativeLine(decision.at)}';
    return _SettingsRow(
      label: _reminderDecisionLabel(id),
      subtitle: subtitle,
      actionLabel: decision == null ? null : AppStrings.settingsNotificationStateDetails,
      onAction: decision == null ? null : () => _copyReminderDecision(decision),
    );
  }

  Future<void> _copyNotificationState(String header) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: header));
    if (mounted) {
      messenger.showSnackBar(const SnackBar(content: Text(AppStrings.settingsNotificationStateCopied)));
    }
  }

  Widget _notificationStateSection() {
    final header = _notificationStateHeader;
    return _SettingsSection(
      title: AppStrings.settingsNotificationStateSection,
      children: [
        for (final id in ReminderPlanner.decisionNotificationIds) _reminderDecisionRow(id),
        if (header != null)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              header,
              style: TextStyle(
                fontFamily: AppFonts.body,
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5),
              ),
            ),
          ),
        _SettingsRow(
          label: AppStrings.settingsNotificationStateDetails,
          onTap: header == null ? null : () => _copyNotificationState(header),
          trailing: const Icon(Icons.copy),
        ),
      ],
    );
  }

  Widget _napSection() {
    return _SettingsSection(
      title: AppStrings.settingsNapSection,
      children: [
        if (!_napFullScreenAllowed)
          _SettingsRow(
            label: AppStrings.napFullScreenMissingRow,
            actionLabel: AppStrings.napFullScreenMissingAction,
            onAction: _openNapFullScreenSettings,
          ),
        _SettingsRow(
          label: AppStrings.settingsNapDefaultDuration,
          trailing: TextButton(
            onPressed: _pickNapDefaultMinutes,
            child: Text('$_napDefaultMinutes ${AppStrings.napMinutesLabel}'),
          ),
        ),
        _SettingsRow(
          label: AppStrings.settingsNapEscalatingSound,
          trailing: thinSwitch(
            context,
            value: _napEscalatingSound,
            onChanged: _setNapEscalatingSound,
          ),
        ),
        _SettingsRow(
          label: AppStrings.settingsNapTestLabel,
          subtitle: _napTestSubtitle(),
          actionLabel: AppStrings.settingsNapTestAction,
          onAction: _napTestBusy ? null : _testNapAlarm,
          trailing: _napTestBusy
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
        ),
      ],
    );
  }

  Widget _appearanceSection(AppearancePreferences appearance) {
    return _SettingsSection(
      title: 'מראה',
      children: [
        _appearanceRow('ערכת נושא', appearance.mode, const {
          AppearanceMode.light: 'בהיר',
          AppearanceMode.dark: 'כהה',
          AppearanceMode.scheduled: 'לפי השעה',
        }),
        _appearanceRow('גודל טקסט', appearance.textSize, const {
          AppearanceTextSize.small: 'קטן',
          AppearanceTextSize.normal: 'רגיל',
          AppearanceTextSize.large: 'גדול',
        }),
        _appearanceRow('צבע הדגשה', appearance.accent, const {
          AppearanceAccent.terracotta: 'טרקוטה',
          AppearanceAccent.pine: 'אורן',
          AppearanceAccent.charcoal: 'פחם',
        }),
        _appearanceRow('גופן כותרות', appearance.headline, const {
          AppearanceHeadline.frankRuhlLibre: 'Frank Ruhl Libre',
          AppearanceHeadline.heebo: 'Heebo',
        }),
      ],
    );
  }

  Widget _appearanceRow<T extends Enum>(
    String label,
    T value,
    Map<T, String> choices,
  ) => _choiceRow(label, value, choices, widget.onAppearanceChanged);

  Widget _choiceRow<T extends Object>(
    String label,
    T value,
    Map<T, String> choices,
    ValueChanged<T>? onChanged,
  ) {
    final theme = Theme.of(context);
    return _SettingsRow(
      label: label,
      trailing: Semantics(
        label: label,
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            elevation: 0,
            dropdownColor: theme.colorScheme.surface,
            style: theme.textTheme.bodyMedium,
            items: [
              for (final MapEntry(key: option, value: name) in choices.entries)
                DropdownMenuItem(value: option, child: Text(name)),
            ],
            onChanged: onChanged == null
                ? null
                : (option) {
                    if (option != null) onChanged(option);
                  },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(AppStrings.settingsTitle)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            if (widget.appearance case final appearance?) ...[
              _appearanceSection(appearance),
              const SizedBox(height: AppSpacing.xxl),
            ],
            _SettingsSection(
              title: AppStrings.settingsPermissionSection,
              children: [
                _SettingsRow(
                  label: _permissionGranted == true
                      ? AppStrings.settingsPermissionGranted
                      : AppStrings.settingsPermissionNotGranted,
                  trailing: _permissionGranted == true
                      ? Icon(Icons.check_circle, color: Theme.of(context).colorScheme.secondary)
                      : TextButton(
                          onPressed: () async {
                            await widget.usageSource.openPermissionSettings();
                            await _checkPermission();
                          },
                          child: const Text(AppStrings.settingsPermissionGrant),
                        ),
                ),
                _SettingsRow(
                  label: AppStrings.settingsHealthWriteToggle,
                  subtitle: _healthWriteStatusMessage,
                  actionLabel: _healthWriteStatus == _HealthWriteStatus.missingOrOutdated
                      ? AppStrings.settingsHealthWriteOpenStore
                      : null,
                  onAction: _healthWriteStatus == _HealthWriteStatus.missingOrOutdated
                      ? () => HealthWriter().openHealthConnectStore()
                      : null,
                  trailing: _healthWriteBusy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : thinSwitch(context, value: _healthWriteEnabled, onChanged: _setHealthWriteEnabled),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xxl),
            _sleepWindowSection(),
            if (widget.clockAlarm case final alarm?) ...[
              const SizedBox(height: AppSpacing.xxl),
              ListenableBuilder(
                listenable: alarm,
                builder: (context, _) => _alarmSection(alarm),
              ),
            ],
            const SizedBox(height: AppSpacing.xxl),
            _SettingsSection(
              title: AppStrings.settingsRemindersSection,
              children: [
                for (final kind in ReminderKind.values) _reminderRow(kind),
                _SettingsRow(
                  label: 'בדיקת ערוץ תזכורת השינה',
                  subtitle: switch (_testNotificationResult) {
                    null => 'הבדיקה שולחת התראה מיידית.',
                    TestNotificationResult.sent => 'התראת הבדיקה נשלחה.',
                    TestNotificationResult.notificationsDisabled =>
                      'התראת הבדיקה לא נשלחה: ההתראות כבויות במכשיר.',
                    TestNotificationResult.failed => 'שליחת התראת הבדיקה נכשלה.',
                  },
                  actionLabel: 'שלח התראת בדיקה עכשיו',
                  onAction: _planner == null || _sendingTestNotification
                      ? null
                      : _sendTestNotification,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xxl),
            _SettingsSection(
              title: AppStrings.settingsSensorSection,
              children: [
                SensorCorroborationRow(
                  enabled: _sensorCorroborationEnabled,
                  busy: _sensorCorroborationBusy,
                  status: _sensorCorroborationStatus,
                  failureReason: _sensorCorroborationFailureReason,
                  onChanged: _setSensorCorroborationEnabled,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xxl),
            _napSection(),
            const SizedBox(height: AppSpacing.xxl),
            _notificationStateSection(),
            const SizedBox(height: AppSpacing.xxl),
            _SettingsSection(
              title: AppStrings.settingsDataSection,
              children: [
                _SettingsRow(
                  label: AppStrings.settingsExportCsv,
                  onTap: _exporting ? null : _exportCsv,
                  trailing: _exporting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.ios_share),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xxl),
            _SettingsSection(
              title: AppStrings.settingsDiagnosticsSection,
              children: [
                _SettingsRow(
                  label: AppStrings.settingsDiagnosticsHealthConnect,
                  subtitle: _healthDiagnostics == null
                      ? null
                      : 'status=${_healthDiagnostics!['status']}, '
                          'providerInstalled=${_healthDiagnostics!['providerInstalled']}, '
                          'sdkInt=${_healthDiagnostics!['sdkInt']}',
                  actionLabel: AppStrings.settingsDiagnosticsCheck,
                  onAction: () => _loadHealthDiagnostics(),
                ),
                _SettingsRow(
                  label: AppStrings.settingsExportLog,
                  onTap: _exportingLog ? null : _exportLog,
                  trailing: _exportingLog
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.ios_share),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xxl),
            Text(
              AppStrings.settingsPrivacySection,
              style: TextStyle(
                fontFamily: AppFonts.body,
                fontWeight: FontWeight.w500,
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              AppStrings.settingsPrivacyBody,
              style: TextStyle(
                fontFamily: AppFonts.body,
                fontSize: 15,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
            const SizedBox(height: AppSpacing.xxl),
            Center(
              child: Text(
                '${AppStrings.settingsAbout} $_appVersion',
                style: TextStyle(
                  fontFamily: AppFonts.body,
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6);
    final hairline =
        Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(fontFamily: AppFonts.body, fontWeight: FontWeight.w500, fontSize: 13, color: muted),
        ),
        const SizedBox(height: AppSpacing.sm),
        Divider(height: 1, thickness: 1, color: hairline),
        for (final child in children) ...[
          child,
          Divider(height: 1, thickness: 1, color: hairline),
        ],
      ],
    );
  }
}

/// The sensor corroboration toggle row. Pure: what it shows is a function of
/// its fields only, so the spinner appears exactly while [busy] is true and
/// every [status] has a line under the label.
class SensorCorroborationRow extends StatelessWidget {
  const SensorCorroborationRow({
    super.key,
    required this.enabled,
    required this.busy,
    required this.status,
    this.failureReason,
    this.onChanged,
  });

  final bool enabled;
  final bool busy;
  final SensorCorroborationStatus status;
  final String? failureReason;
  final ValueChanged<bool>? onChanged;

  /// No default branch on purpose: a new [SensorCorroborationStatus] value
  /// fails to compile here instead of silently showing nothing.
  static String subtitleFor(SensorCorroborationStatus status, String? failureReason, bool enabled) =>
      switch (status) {
        SensorCorroborationStatus.none =>
          enabled ? AppStrings.settingsSensorEnabled : AppStrings.settingsSensorExplanation,
        SensorCorroborationStatus.unavailable => AppStrings.settingsSensorUnavailable,
        SensorCorroborationStatus.permissionDenied => AppStrings.settingsSensorDenied,
        SensorCorroborationStatus.requestFailed => AppStrings.settingsSensorRequestFailed(
            (failureReason == null || failureReason.trim().isEmpty) ? 'unknown error' : failureReason.trim(),
          ),
      };

  @override
  Widget build(BuildContext context) {
    return _SettingsRow(
      label: AppStrings.settingsSensorToggle,
      subtitle: subtitleFor(status, failureReason, enabled),
      trailing: busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : thinSwitch(context, value: enabled, onChanged: onChanged),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.label,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.actionLabel,
    this.onAction,
  });

  final String label;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final muted = ink.withValues(alpha: 0.6);
    final row = InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.md),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(fontFamily: AppFonts.body, fontSize: 15, color: ink)),
                  if (subtitle != null) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      subtitle!,
                      style: TextStyle(fontFamily: AppFonts.body, fontSize: 13, color: muted),
                    ),
                  ],
                  if (actionLabel != null)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: onAction,
                        style: TextButton.styleFrom(padding: EdgeInsets.zero),
                        child: Text(actionLabel!),
                      ),
                    ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
    return onTap == null ? row : PressScale(child: row);
  }
}

/// A [Switch] styled with a 2px drawn track outline instead of the default
/// Material filled track, matching the rest of the screen's hairline
/// styling. Stays a real [Switch] (not a bespoke widget) so it keeps the
/// platform's built-in tap handling, press feedback, and semantics.
Widget thinSwitch(BuildContext context, {required bool value, required ValueChanged<bool>? onChanged}) {
  final hairline =
      Theme.of(context).brightness == Brightness.dark ? AppColorsDark.cardBorder : AppColorsLight.cardBorder;
  final accent = Theme.of(context).colorScheme.secondary;
  final ink = Theme.of(context).colorScheme.onSurface;

  Color resolve(Set<WidgetState> states, Color onColor, Color offColor) {
    final color = states.contains(WidgetState.selected) ? onColor : offColor;
    return states.contains(WidgetState.disabled) ? color.withValues(alpha: 0.4) : color;
  }

  return Switch(
    value: value,
    onChanged: onChanged,
    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    trackColor: const WidgetStatePropertyAll(Colors.transparent),
    trackOutlineColor: WidgetStateProperty.resolveWith((states) => resolve(states, accent, hairline)),
    trackOutlineWidth: const WidgetStatePropertyAll(2),
    thumbColor: WidgetStateProperty.resolveWith((states) => resolve(states, accent, ink.withValues(alpha: 0.5))),
  );
}
