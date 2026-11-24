import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../data/night_repository.dart';
import 'error_log.dart';
import 'learned_bedtime.dart';
import 'models.dart';
import 'sensor_motion.dart';
import 'sensor_source.dart';
import 'sleep_algorithm.dart';
import 'sleep_window_preference.dart';
import 'usage_source.dart';

/// Hebrew copy for the evening and morning sleep reminders.
class ReminderCopy {
  static const eveningTitle = 'כבר כמעט זמן לישון';
  static const eveningBody =
      'עוד חצי שעה השעה שבה אתה הולך לישון בדרך כלל. כבה את המסך ותן לעצמך להירדם.';
  static const snoozeTitle = 'עדיין ער?';
  static const snoozeBody = 'אם אתה מתכונן לישון, זה זמן טוב להניח את הטלפון.';
  static const morningTitle = 'בוקר טוב';

  static String morningBody(Duration sleepDuration, int awakenings) {
    final hours = sleepDuration.inHours;
    final minutes = sleepDuration.inMinutes.remainder(60);
    return 'ישנת הלילה $hours שעות ו-$minutes דקות. מספר יקיצות: $awakenings.';
  }
}

enum ReminderKind { evening, morning, stillAwake, missingNight }

enum ReminderState {
  waitingForNight,
  nightExists,
  nightStarted,
  usageDenied,
  sleepWindowTooShort,
  off,
  scheduled,
  unscheduled,
  notificationsDisabled,
  exactAlarmDenied,
  unavailable,
}

typedef ReminderStatus = ({ReminderState state, DateTime? time});

enum TestNotificationResult { sent, notificationsDisabled, failed }

/// The last scheduling decision recorded for one reminder notification id:
/// why it was scheduled or skipped ([reason]), when that decision was made
/// ([at]), and the local time it was scheduled or shown for, if any ([next]).
class ReminderDecision {
  const ReminderDecision({
    required this.id,
    required this.reason,
    required this.at,
    this.next,
  });

  final int id;
  final String reason;
  final DateTime at;
  final DateTime? next;

  /// The raw record, for copying into a bug report.
  String get rawText =>
      'id=$id reason=$reason at=${at.toIso8601String()} '
      'next=${next?.toIso8601String() ?? '-'}';
}

const _alarmChannel = MethodChannel('sheket/reminder_alarms');

@pragma('vm:entry-point')
Future<void> reminderAction(NotificationResponse response) async {
  if (response.actionId != ReminderPlanner.snoozeActionId) return;
  final actionTime = DateTime.now();
  try {
    await PlatformUsageSource.recordReminderAction(actionTime);
  } catch (error) {
    ErrorLog.instance.trace('reminder.action_record_failed', error.toString());
  }
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  try {
    await ReminderPlanner(
      nightRepository: SqfliteNightRepository(),
      notifications: FlutterLocalNotificationsPlugin(),
      prefs: prefs,
    ).snoozeEvening();
  } catch (error) {
    ErrorLog.instance.trace('reminder.snooze_failed', error.toString());
  } finally {
    await ErrorLog.instance.flush();
  }
}

Future<void> runBackgroundReminder() async {
  try {
    final delivery = await _alarmChannel.invokeMapMethod<String, int>(
      'delivery',
    );
    if (delivery == null) return;
    final prefs = await SharedPreferences.getInstance();
    final planner = ReminderPlanner(
      nightRepository: SqfliteNightRepository(),
      notifications: FlutterLocalNotificationsPlugin(),
      prefs: prefs,
      usageSource: PlatformUsageSource(),
      sensorSource: PlatformSensorSource(),
    );
    final id = delivery['id']!;
    if (id == 0) {
      await planner.restoreEvening();
      await planner.rearmMorning();
    } else {
      await planner.deliverAlarm(
        id,
        DateTime.fromMillisecondsSinceEpoch(delivery['time']!),
      );
    }
  } catch (error) {
    ErrorLog.instance.trace('reminder.background_failed', error.toString());
  } finally {
    await ErrorLog.instance.flush();
    await _alarmChannel.invokeMethod<void>('done');
  }
}

class ReminderPlanner {
  ReminderPlanner({
    required NightRepository nightRepository,
    required FlutterLocalNotificationsPlugin notifications,
    required SharedPreferences prefs,
    UsageSource? usageSource,
    SensorSource? sensorSource,
    DateTime Function()? clock,
    // Keep the public parameter names independent of the private fields.
    // ignore: prefer_initializing_formals
  }) : _nightRepository = nightRepository,
       _notifications = notifications, // ignore: prefer_initializing_formals
       _prefs = prefs, // ignore: prefer_initializing_formals
       _usageSource = usageSource, // ignore: prefer_initializing_formals
       _sensorSource = sensorSource, // ignore: prefer_initializing_formals
       _now = clock ?? DateTime.now;

  final NightRepository _nightRepository;
  final FlutterLocalNotificationsPlugin _notifications;
  final SharedPreferences _prefs;

  final UsageSource? _usageSource;
  final SensorSource? _sensorSource;
  final DateTime Function() _now;

  static Future<void> initialize(
    FlutterLocalNotificationsPlugin notifications,
  ) async {
    await notifications.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('ic_notification'),
      ),
      onDidReceiveBackgroundNotificationResponse: reminderAction,
    );
  }

  static const stillAwakeNotificationId = 1005;
  static const missingNightNotificationId = 1006;
  static const morningCheckId = 1007;
  static const nightCheckId = 1008;
  static const _nightCheckInterval = Duration(minutes: 15);
  static const _clearedEveningDateKey = 'reminder_cleared_evening_date';
  static const _morningCheckTime = Duration(hours: 11);
  static const snoozeActionId = 'snooze_evening';

  static const eveningNotificationId = 1001;
  static const morningNotificationId = 1002;
  static const snoozeNotificationId = 1003;

  /// The reminders a last-decision record is kept for, and the order they
  /// should be shown in Settings.
  static const decisionNotificationIds = [
    eveningNotificationId,
    morningNotificationId,
    stillAwakeNotificationId,
    missingNightNotificationId,
  ];
  static const _decisionKeyPrefix = 'reminder_decision_';

  /// Reads the last recorded decision for [id], or null if none was ever
  /// persisted or the stored record is unreadable.
  static ReminderDecision? readDecision(SharedPreferences prefs, int id) {
    final raw = prefs.getString('$_decisionKeyPrefix$id');
    if (raw == null) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return ReminderDecision(
        id: id,
        reason: map['reason'] as String,
        at: DateTime.parse(map['at'] as String),
        next: map['next'] == null
            ? null
            : DateTime.parse(map['next'] as String),
      );
    } catch (_) {
      return null;
    }
  }

  static const _eveningEnabledKey = 'reminder_evening_enabled';
  static const _morningEnabledKey = 'reminder_morning_enabled';
  static const _lastMorningDateKey = 'reminder_last_morning_date';
  static const _lastTimeZoneKey = 'reminder_last_timezone';

  static bool _tzDatabaseInitialized = false;

  static const permissionAskedKey = 'reminder_permission_asked';
  static const _settingsChannel = MethodChannel('sheket/reminders');
  static const _testNotificationId = 1004;

  static const fallbackBedtime = Duration(hours: 22, minutes: 45);
  static const eveningLeadTime = Duration(minutes: 30);
  // How long a detected window's end may lag behind `now` and still count
  // as "the night is still running" rather than a stale, already-ended one.
  static const _nightStillRunningSlack = Duration(minutes: 30);
  // A screen-off stretch younger than this is as likely to be a brief
  // bedtime-adjacent off/on blip as an actual night starting; only a
  // stretch that has run this long is trusted to cancel the reminder.
  static const nightStartedMinAge = Duration(minutes: 30);
  // The reminder the user is about to receive must never be taken away by
  // a detector decision made in the last few minutes before it fires.
  static const _reminderImminentGuard = Duration(minutes: 5);
  static const snoozeDuration = Duration(minutes: 15);
  static const morningDelay = Duration(minutes: 20);
  static const morningBracketStart = Duration(hours: 5);
  static const morningBracketEnd = Duration(hours: 12);
  static const lookbackDays = bedtimeLookbackDays;
  static const minNightsForLearning = minNightsForBedtime;

  static const _eveningChannel = AndroidNotificationDetails(
    'evening_reminder',
    'תזכורת שינה',
    icon: 'ic_notification',
    importance: Importance.high,
    priority: Priority.high,
    actions: [
      AndroidNotificationAction(
        snoozeActionId,
        "עוד 15 דק'",
        showsUserInterface: false,
      ),
    ],
  );

  static const _morningChannel = AndroidNotificationDetails(
    'morning_summary',
    'סיכום שינה',
    icon: 'ic_notification',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
  );

  static const _stillAwakeChannel = AndroidNotificationDetails(
    'still_awake',
    'עוד ער',
    icon: 'ic_notification',
  );
  static const _missingNightChannel = AndroidNotificationDetails(
    'missing_night',
    'הלילה לא זוהה',
    icon: 'ic_notification',
  );

  static String _enabledKey(ReminderKind kind) => switch (kind) {
    ReminderKind.evening => _eveningEnabledKey,
    ReminderKind.morning => _morningEnabledKey,
    ReminderKind.stillAwake => 'reminder_still_awake_enabled',
    ReminderKind.missingNight => 'reminder_missing_night_enabled',
  };

  static AndroidNotificationDetails _channelFor(ReminderKind kind) =>
      switch (kind) {
        ReminderKind.evening => _eveningChannel,
        ReminderKind.morning => _morningChannel,
        ReminderKind.stillAwake => _stillAwakeChannel,
        ReminderKind.missingNight => _missingNightChannel,
      };

  bool enabled(ReminderKind kind) => _prefs.getBool(_enabledKey(kind)) ?? true;

  bool get eveningEnabled => enabled(ReminderKind.evening);
  bool get morningEnabled => enabled(ReminderKind.morning);

  Future<void> setEveningEnabled(bool value) =>
      setEnabled(ReminderKind.evening, value);
  Future<void> setMorningEnabled(bool value) =>
      setEnabled(ReminderKind.morning, value);

  Future<void> setEnabled(ReminderKind kind, bool value) async {
    await _prefs.setBool(_enabledKey(kind), value);
    switch (kind) {
      case ReminderKind.evening:
        await scheduleEvening();
        await _planNightCheck();
      case ReminderKind.morning:
        if (value) {
          await _planMorningSummary();
        } else {
          await _notifications.cancel(morningNotificationId);
          await _skip(morningNotificationId, 'disabled');
        }
        if (_usageSource != null) {
          await _planMorningCheck();
          await _planNightCheck();
        }
      case ReminderKind.stillAwake:
        await planStillAwake();
        await _planMorningCheck();
      case ReminderKind.missingNight:
        await planMissingNight();
    }
  }

  AndroidFlutterLocalNotificationsPlugin? get _android => _notifications
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();

  Future<bool> _notificationsEnabled(AndroidNotificationDetails channel) async {
    final android = _android;
    if (android == null) return true;
    if (await android.areNotificationsEnabled() != true) return false;
    final channels = await android.getNotificationChannels();
    return !(channels?.any(
          (entry) =>
              entry.id == channel.channelId &&
              entry.importance == Importance.none,
        ) ??
        false);
  }

  Future<ReminderState?> _blockedBy(AndroidNotificationDetails channel) async {
    if (!await _notificationsEnabled(channel)) {
      return ReminderState.notificationsDisabled;
    }
    final android = _android;
    if (android != null &&
        await android.canScheduleExactNotifications() != true) {
      return ReminderState.exactAlarmDenied;
    }
    return null;
  }

  Future<ReminderStatus> status({
    bool morning = false,
    ReminderKind? kind,
  }) async {
    final reminder =
        kind ?? (morning ? ReminderKind.morning : ReminderKind.evening);
    if (!enabled(reminder)) {
      return (state: ReminderState.off, time: null);
    }
    try {
      final blocked = await _blockedBy(_channelFor(reminder));
      if (blocked != null) return (state: blocked, time: null);

      if (reminder == ReminderKind.stillAwake ||
          reminder == ReminderKind.missingNight) {
        if (!await _hasUsageAccess()) {
          return (state: ReminderState.usageDenied, time: null);
        }
        final stillAwake = reminder == ReminderKind.stillAwake;
        final stillAwakeTime = stillAwake ? await _nextStillAwake() : null;
        if (stillAwake && stillAwakeTime == null) {
          return (
            state: SleepWindowPreference.read(_prefs) == null
                ? ReminderState.waitingForNight
                : ReminderState.sleepWindowTooShort,
            time: null,
          );
        }
        final id = stillAwake
            ? stillAwakeNotificationId
            : missingNightNotificationId;
        final millis = await _alarmChannel.invokeMethod<int>('time', {
          'id': id,
        });
        if (millis != null) {
          final time = DateTime.fromMillisecondsSinceEpoch(millis);
          if (time.isAfter(_now())) {
            return (state: ReminderState.scheduled, time: time);
          }
        }
        final now = _now();
        if (stillAwake) {
          if (await _nightStarted(
            stillAwakeTime!.subtract(eveningLeadTime),
            now,
          )) {
            return (state: ReminderState.nightStarted, time: null);
          }
        } else if (await _nightForMorning(
              _nextOccurrence(_morningCheckTime),
              completed: false,
            ) !=
            null) {
          return (state: ReminderState.nightExists, time: null);
        }
        return (state: ReminderState.unavailable, time: null);
      }
      final pending = await _notifications.pendingNotificationRequests();
      for (final id
          in reminder == ReminderKind.morning
              ? [morningNotificationId]
              : [snoozeNotificationId, eveningNotificationId]) {
        if (!pending.any((request) => request.id == id)) continue;
        final saved = _prefs.getInt(_scheduleTimeKey(id));
        if (saved == null) continue;
        var time = DateTime.fromMillisecondsSinceEpoch(saved);
        if (id == eveningNotificationId && !time.isAfter(_now())) {
          time = _nextOccurrence(
            Duration(hours: time.hour, minutes: time.minute),
          );
        }
        if (time.isAfter(_now())) {
          return (state: ReminderState.scheduled, time: time);
        }
      }
      return (
        state:
            reminder == ReminderKind.morning &&
                await _nightForMorning(_now()) == null
            ? ReminderState.waitingForNight
            : ReminderState.unscheduled,
        time: null,
      );
    } on PlatformException catch (error) {
      ErrorLog.instance.trace('reminder.status_failed', error.code);
      return (state: ReminderState.unavailable, time: null);
    } on MissingPluginException {
      return (state: ReminderState.unavailable, time: null);
    }
  }

  Future<void> restoreEvening() => scheduleEvening();

  Future<void> rearmMorning() async {
    await _planMorningSummary();
    if (_usageSource == null) return;
    await planStillAwake();
    await planMissingNight();
    await _planNightCheck();
  }

  Future<void> _planMorningSummary({bool syncNight = false}) async {
    final now = _now().toLocal();
    final source = _usageSource;
    final since = _yesterdayNoon(now);
    if (source != null && await _hasUsageAccess()) {
      final events = await source.queryEvents(since, now);
      final window = await _windowForEvents(events);
      final unlock = (window?.observedEnd ?? window?.end)?.toLocal();
      if (unlock != null &&
          unlock.year == now.year &&
          unlock.month == now.month &&
          unlock.day == now.day) {
        if (syncNight) {
          await _nightRepository.syncFromUsageSource(
            source,
            sensorSource: _sensorSource,
            lookbackDays: 1,
            now: now,
          );
        }
        await onFirstUnlock(unlock);
        return;
      }
    }
    // A saved night can outlive the usage events that originally detected it.
    await _scheduleMorning(now, observedUnlock: false);
  }

  Future<void> openSystemSettings(ReminderState state) async {
    final method = switch (state) {
      ReminderState.notificationsDisabled => 'openNotificationSettings',
      ReminderState.exactAlarmDenied => 'openExactAlarmSettings',
      ReminderState.waitingForNight ||
      ReminderState.nightExists ||
      ReminderState.nightStarted ||
      ReminderState.usageDenied ||
      ReminderState.sleepWindowTooShort ||
      ReminderState.off ||
      ReminderState.scheduled ||
      ReminderState.unscheduled ||
      ReminderState.unavailable => null,
    };
    if (method != null) await _settingsChannel.invokeMethod<void>(method);
  }

  Future<TestNotificationResult> showTestNotification() async {
    try {
      if (!await _notificationsEnabled(_eveningChannel)) {
        return TestNotificationResult.notificationsDisabled;
      }
      await _notifications.show(
        _testNotificationId,
        'התראת בדיקה',
        'זוהי התראת בדיקה בערוץ תזכורת השינה של שקט.',
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'evening_reminder',
            'תזכורת שינה',
            icon: 'ic_notification',
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
      );
      return TestNotificationResult.sent;
    } on PlatformException catch (error) {
      ErrorLog.instance.trace(
        'reminder.test_failed',
        error.toString().replaceAll(RegExp(r'[\r\n]+'), ' '),
      );
      return TestNotificationResult.failed;
    } on MissingPluginException catch (error) {
      ErrorLog.instance.trace('reminder.test_failed', error.toString());
      return TestNotificationResult.failed;
    }
  }

  /// Requests the runtime permissions the reminders need: POST_NOTIFICATIONS
  /// (Android 13+) and the exact-alarm permission (Android 12+). Returns
  /// whether both were granted. No-ops (returning true) on platforms
  /// without an Android implementation.
  Future<bool> requestPermissions() async {
    final android = _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android == null) return true;
    final notificationsGranted =
        await android.requestNotificationsPermission() ?? false;
    final exactAlarmsGranted =
        await android.requestExactAlarmsPermission() ?? false;
    return notificationsGranted && exactAlarmsGranted;
  }

  /// The learned average bedtime, as a time-of-day [Duration] since
  /// midnight, derived from the last [lookbackDays] nights. Falls back to
  /// [fallbackBedtime] when fewer than [minNightsForLearning] are on record.
  ///
  /// Bedtimes are averaged on a continuous night axis rather than as plain
  /// clock minutes: a bedtime before noon (e.g. 00:30) is treated as
  /// belonging to the previous night and shifted by +24h before averaging,
  /// since an ordinary mean of times either side of midnight (23:30, 00:30)
  /// would otherwise average to a time near noon instead of near midnight.
  Future<Duration> learnedBedtime() async =>
      await _learnedBedtime() ?? fallbackBedtime;

  Future<Duration?> _learnedBedtime() async {
    final since = _now().subtract(const Duration(days: lookbackDays));
    final nights = await _nightRepository.nightsSince(since);
    return averageBedtime(nights.map((night) => night.startUtc));
  }

  Future<Duration> get eveningReminderTime async {
    final window = SleepWindowPreference.read(_prefs);
    final bedtime = window == null
        ? await learnedBedtime()
        : Duration(minutes: window.startMinute);
    return _normalizeTimeOfDay(bedtime - eveningLeadTime);
  }

  /// Schedules (or reschedules) the evening reminder for its next
  /// occurrence. A no-op when the user has disabled it.
  Future<void> scheduleEvening() async {
    if (!eveningEnabled) {
      await _cancelEvening('disabled');
      return;
    }
    final now = _now();
    final bounds = await _eveningBounds(now);
    final started = await _clearEveningIfNightStarted(bounds.floor, now);
    final blocked = await _blockedBy(_eveningChannel);
    if (blocked != null) return _skip(eveningNotificationId, blocked.name);

    await _scheduleDailyEvening(after: started ? bounds.ceiling : null);
  }

  Future<void> _scheduleDailyEvening({DateTime? after}) async {
    final location = await _localTimeZone();
    final reminderTimeOfDay = await eveningReminderTime;

    final next = _nextOccurrence(reminderTimeOfDay);
    final skipTonight = after != null && !next.isAfter(after);
    // A daily time match would pick tonight even if the date were tomorrow.
    await _schedule(
      eveningNotificationId,
      ReminderCopy.eveningTitle,
      ReminderCopy.eveningBody,
      tz.TZDateTime.from(
        skipTonight ? _nextOccurrence(reminderTimeOfDay, after: after) : next,
        location,
      ),
      _eveningChannel,
      repeatDaily: !skipTonight,
    );
  }

  Future<({DateTime floor, DateTime ceiling})> _eveningBounds(
    DateTime now,
  ) async {
    final start = await eveningReminderTime;
    final noon = DateTime(
      now.year,
      now.month,
      now.day - (now.hour < 12 ? 1 : 0),
      12,
    );
    final floor = DateTime(
      noon.year,
      noon.month,
      noon.day + (start.inHours < 12 ? 1 : 0),
      start.inHours,
      start.inMinutes.remainder(60),
    );
    final window = SleepWindowPreference.read(_prefs);
    final ceiling =
        window?.boundsFor(noon).ceiling ??
        DateTime(noon.year, noon.month, noon.day + 1, 12);
    return (floor: floor, ceiling: ceiling);
  }

  Future<void> _cancelEvening(String reason) async {
    for (final id in [eveningNotificationId, snoozeNotificationId]) {
      await _notifications.cancel(id);
      ErrorLog.instance.trace('reminder.cancel', 'id=$id reason=$reason');
      if (id == eveningNotificationId) await _recordDecision(id, reason);
    }
  }

  Future<bool> _clearEveningIfNightStarted(DateTime floor, DateTime now) async {
    final key = sleepDateKey(now);
    if (_prefs.getString(_clearedEveningDateKey) == key) return true;
    if (!await _nightStarted(floor, now, requireMinAge: true)) return false;
    if (await _reminderIsImminent(now)) {
      ErrorLog.instance.trace(
        'reminder.evening_kept',
        'reason=reminder_imminent now=${now.toIso8601String()}',
      );
      return false;
    }
    await _cancelEvening('night_started');
    await _prefs.setString(_clearedEveningDateKey, key);
    return true;
  }

  Future<void> snoozeEvening() async {
    const id = snoozeNotificationId;
    if (!eveningEnabled) return _skip(id, 'disabled');
    final now = _now();
    final time = now.add(snoozeDuration);
    final bounds = await _eveningBounds(now);
    if (await _clearEveningIfNightStarted(bounds.floor, now)) {
      return _skip(id, 'night_started');
    }
    if (now.isBefore(bounds.floor) || !time.isBefore(bounds.ceiling)) {
      return _skip(id, 'outside_sleep_window');
    }
    final blocked = await _blockedBy(_eveningChannel);
    if (blocked != null) return _skip(id, blocked.name);
    await _cancelEvening('snoozed');
    final location = await _localTimeZone();
    await _schedule(
      id,
      ReminderCopy.snoozeTitle,
      ReminderCopy.snoozeBody,
      tz.TZDateTime.from(time, location),
      _eveningChannel,
    );
    await _scheduleDailyEvening();
  }

  /// Called with the timestamp of the day's first unlock. Schedules the
  /// morning summary [morningDelay] later, reporting the latest recorded
  /// night's duration. A no-op if already scheduled for this calendar day,
  /// if there is no recorded night yet, or if disabled by the user.
  Future<void> onFirstUnlock(DateTime unlockAt) =>
      _scheduleMorning(unlockAt, observedUnlock: true);

  Future<void> _scheduleMorning(
    DateTime unlockAt, {
    required bool observedUnlock,
  }) async {
    const id = morningNotificationId;
    final now = _now();
    unlockAt = unlockAt.toLocal();
    final day = DateTime(unlockAt.year, unlockAt.month, unlockAt.day);
    final tomorrow = DateTime(day.year, day.month, day.day + 1);
    if (!now.isBefore(tomorrow)) return _skip(id, 'unlock_day_elapsed');
    if (!morningEnabled) return _skip(id, 'disabled');

    final dayKey = day.toIso8601String();
    if (_prefs.getString(_lastMorningDateKey) == dayKey) {
      final scheduled = _prefs.getInt(_scheduleTimeKey(id));
      if (scheduled == null ||
          scheduled > now.millisecondsSinceEpoch ||
          !(await _notifications.pendingNotificationRequests()).any(
            (request) => request.id == id,
          )) {
        return _skip(id, 'already_scheduled_today');
      }
    }

    final latest = await _nightForMorning(unlockAt, completed: false);
    if (latest == null) return _skip(id, 'no_night_for_unlock_day');
    if (!observedUnlock && latest.endUtc.isAfter(now)) {
      return _skip(id, 'night_not_completed');
    }
    // A user correction or end offset can put the saved end after the observed
    // unlock. A completed screen-event window already establishes the wake.
    final rawTarget = (observedUnlock ? unlockAt : latest.endUtc).add(
      morningDelay,
    );
    final target = _clampToMorningBracket(rawTarget);
    if (target != rawTarget) {
      ErrorLog.instance.trace(
        'reminder.morning_deferred',
        'from=$rawTarget to=$target',
      );
    }
    final body = ReminderCopy.morningBody(latest.duration, latest.awakenings);
    if (!target.isAfter(now.add(const Duration(seconds: 2)))) {
      if (!await _notificationsEnabled(_morningChannel)) {
        return _skip(id, 'notificationsDisabled');
      }
      await _notifications.cancel(id);
      await _notifications.show(
        id,
        ReminderCopy.morningTitle,
        body,
        const NotificationDetails(android: _morningChannel),
      );
      ErrorLog.instance.trace('reminder.show', 'id=$id local=${_now()}');
      await _recordDecision(id, 'sent', next: _now());
    } else {
      final blocked = await _blockedBy(_morningChannel);
      if (blocked != null) return _skip(id, blocked.name);
      final location = await _localTimeZone();
      if (!await _schedule(
        id,
        ReminderCopy.morningTitle,
        body,
        tz.TZDateTime.from(target, location),
        _morningChannel,
      )) {
        return;
      }
    }
    await _prefs.setString(_lastMorningDateKey, dayKey);
  }

  // The morning summary is only ever delivered inside the 05:00-12:00 local
  // bracket. A night that ends late (e.g. 23:58) would otherwise push its
  // +20-minute target past midnight instead of into the next morning.
  DateTime _clampToMorningBracket(DateTime target) {
    final local = target.toLocal();
    final day = DateTime(local.year, local.month, local.day);
    final bracketStart = day.add(morningBracketStart);
    final bracketEnd = day.add(morningBracketEnd);
    if (local.isBefore(bracketStart)) return bracketStart;
    if (!local.isBefore(bracketEnd)) {
      return day.add(const Duration(days: 1)).add(morningBracketStart);
    }
    return target;
  }

  DateTime _yesterdayNoon(DateTime morning) =>
      DateTime(morning.year, morning.month, morning.day - 1, 12);

  Future<Night?> _nightForMorning(
    DateTime morning, {
    bool completed = true,
  }) async {
    final night = await _nightRepository.nightForSleepDate(
      _yesterdayNoon(morning),
    );
    if (night == null || (completed && night.endUtc.isAfter(morning))) {
      return null;
    }
    return night;
  }

  Future<bool> _hasUsageAccess() async =>
      await _usageSource?.hasPermission() ?? false;

  /// Whether there is real evidence that tonight's night has already begun:
  /// a stored night or a detected screen-off window that actually starts at
  /// or after [bedtime] (the evening floor) and is either still running or
  /// ended only moments ago. A window that merely exists somewhere since
  /// noon, or that ended hours before [now], is not such evidence; every
  /// time a candidate is rejected on those grounds, a `reminder.evening_kept`
  /// trace line records why.
  Future<bool> _nightStarted(
    DateTime bedtime,
    DateTime now, {
    bool requireMinAge = false,
  }) async {
    final local = bedtime.toLocal();
    final noon = DateTime(
      local.year,
      local.month,
      local.day - (local.hour < 12 ? 1 : 0),
      12,
    );
    final night = await _nightRepository.nightForSleepDate(noon);
    if (night != null) {
      if (!night.startUtc.isAfter(now) &&
          !night.startUtc.isBefore(bedtime) &&
          withinStartBracket(night.startUtc.toLocal())) {
        return true;
      }
      _traceEveningKept(
        'stored_night_outside_bracket',
        night.startUtc,
        night.endUtc,
      );
    }
    if (_usageSource == null || !now.isAfter(noon)) return false;
    final events = await _usageSource.queryEvents(noon, now);
    final window = findSleepWindow(
      events,
      preferredWindow: SleepWindowPreference.read(_prefs),
    );
    if (window != null) {
      return _windowIsFreshEvidence(
        window.start,
        window.end,
        stillOpen: false,
        bedtime: bedtime,
        now: now,
        requireMinAge: requireMinAge,
      );
    }
    DateTime? offSince;
    DateTime? offUntil;
    for (final event in events) {
      if (event.type == ScreenEventType.screenNonInteractive) {
        offSince = event.timestamp;
        offUntil = null;
      } else if (event.type == ScreenEventType.screenInteractive ||
          event.type == ScreenEventType.deviceShutdown) {
        if (offSince != null) offUntil = event.timestamp;
      }
    }
    if (offSince == null) return false;
    return _windowIsFreshEvidence(
      offSince,
      offUntil ?? now,
      stillOpen: offUntil == null,
      bedtime: bedtime,
      now: now,
      requireMinAge: requireMinAge,
    );
  }

  Future<bool> _windowIsFreshEvidence(
    DateTime start,
    DateTime end, {
    required bool stillOpen,
    required DateTime bedtime,
    required DateTime now,
    required bool requireMinAge,
  }) async {
    if (start.isBefore(bedtime)) {
      _traceEveningKept('window_before_floor', start, end);
      return false;
    }
    final age = now.difference(start);
    if (requireMinAge && age < nightStartedMinAge) {
      ErrorLog.instance.trace(
        'reminder.evening_kept',
        'reason=window_too_young start=${start.toIso8601String()} '
            'end=${end.toIso8601String()} age=${age.inMinutes}m',
      );
      return false;
    }
    if (!stillOpen && now.difference(end) > _nightStillRunningSlack) {
      _traceEveningKept('window_ended_earlier', start, end);
      return false;
    }
    final sensorSource = _sensorSource;
    if (sensorSource != null) {
      final events = await sensorSource.eventsSince(start);
      final motion = sensorMotionInWindow(events, start, end);
      if (motion.hasMeaningfulMotion) {
        ErrorLog.instance.trace(
          'reminder.evening_kept',
          'reason=motion_in_window start=${start.toIso8601String()} '
              'end=${end.toIso8601String()} '
              'stretches=${motion.motionStretchCount}',
        );
        return false;
      }
    }
    return true;
  }

  void _traceEveningKept(String reason, DateTime start, DateTime end) {
    ErrorLog.instance.trace(
      'reminder.evening_kept',
      'reason=$reason start=${start.toIso8601String()} '
          'end=${end.toIso8601String()}',
    );
  }

  Future<void> planStillAwake() async {
    const id = stillAwakeNotificationId;
    if (!enabled(ReminderKind.stillAwake)) {
      await _notifications.cancel(id);
      return _skipAlarm(id, 'disabled');
    }
    final blocked = await _blockedBy(_stillAwakeChannel);
    if (blocked != null) return _skipAlarm(id, blocked.name);
    if (!await _hasUsageAccess()) return _skipAlarm(id, 'usageDenied');
    final time = await _nextStillAwake();
    if (time == null) {
      return _skipAlarm(
        id,
        SleepWindowPreference.read(_prefs) == null
            ? 'no_learned_bedtime'
            : 'sleepWindowTooShort',
      );
    }
    final start = time.subtract(eveningLeadTime);
    if (await _nightStarted(start, _now())) {
      return _skipAlarm(id, 'nightStarted');
    }
    await _scheduleAlarm(id, time);
  }

  Future<DateTime?> _nextStillAwake() async {
    final window = SleepWindowPreference.read(_prefs);
    final bedtime = window == null
        ? await _learnedBedtime()
        : Duration(minutes: window.startMinute);
    if (bedtime == null) return null;
    final time = _nextOccurrence(
      _normalizeTimeOfDay(bedtime + eveningLeadTime),
    );
    if (window != null &&
        !time.isBefore(
          window.boundsFor(time.subtract(eveningLeadTime)).ceiling,
        )) {
      return null;
    }
    return time;
  }

  Future<void> planMissingNight() async {
    const id = missingNightNotificationId;
    final time = _nextOccurrence(_morningCheckTime);
    if (!enabled(ReminderKind.missingNight)) {
      await _notifications.cancel(id);
      await _skipAlarm(id, 'disabled');
    } else if (await _blockedBy(_missingNightChannel) case final blocked?) {
      await _skipAlarm(id, blocked.name);
    } else if (!await _hasUsageAccess()) {
      await _skipAlarm(id, 'usageDenied');
    } else if (await _nightForMorning(time, completed: false) != null) {
      await _skipAlarm(id, 'nightExists');
    } else {
      await _scheduleAlarm(id, time);
    }
    await _planMorningCheck();
  }

  Future<void> _planMorningCheck() async {
    const id = morningCheckId;
    final missingCheck = await _alarmChannel.invokeMethod<int>('time', {
      'id': missingNightNotificationId,
    });
    if (missingCheck != null) return _skipAlarm(id, 'covered_by_missing_check');
    if (!await _hasUsageAccess()) return _skipAlarm(id, 'usageDenied');
    for (final kind in [
      ReminderKind.stillAwake,
      ReminderKind.morning,
      ReminderKind.missingNight,
    ]) {
      if (enabled(kind) && await _blockedBy(_channelFor(kind)) == null) {
        return _scheduleAlarm(id, _nextOccurrence(_morningCheckTime));
      }
    }
    await _skipAlarm(id, 'no_enabled_and_permitted_reminder');
  }

  Future<DateTime?> _alarmTime(int id) async {
    final millis = await _alarmChannel.invokeMethod<int>('time', {'id': id});
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }

  // Usage events are queried on demand. Wake during the sleep window so the
  // night can be detected even if the activity stays closed.
  Future<void> _planNightCheck() async {
    if (_usageSource == null) return;
    const id = nightCheckId;
    if ((!morningEnabled && !eveningEnabled) || !await _hasUsageAccess()) {
      return _cancelAlarm(id);
    }
    final now = _now();
    final bounds = await _eveningBounds(now);
    final dayKey = DateTime(now.year, now.month, now.day).toIso8601String();
    final finished =
        now.hour < 12 &&
        (!morningEnabled || _prefs.getString(_lastMorningDateKey) == dayKey) &&
        (!eveningEnabled ||
            _prefs.getString(_clearedEveningDateKey) == sleepDateKey(now));
    final limit = bounds.ceiling.add(morningDelay);
    final DateTime next;
    if (now.isBefore(bounds.floor)) {
      next = bounds.floor;
    } else if (finished || !now.isBefore(limit)) {
      next = _nextOccurrence(await eveningReminderTime);
    } else {
      final pending = await _alarmTime(id);
      next = now.add(_nightCheckInterval);
      if (pending != null && pending.isAfter(now) && !pending.isAfter(next)) {
        return;
      }
    }
    await _scheduleAlarm(id, next);
  }

  Future<void> _skip(int id, String reason) async {
    ErrorLog.instance.trace(
      'reminder.schedule_skipped',
      'id=$id reason=$reason',
    );
    await _recordDecision(id, reason);
  }

  Future<void> _skipAlarm(int id, String reason) async {
    await _skip(id, reason);
    await _cancelAlarm(id);
  }

  /// Persists the last decision for [id] (one of [decisionNotificationIds])
  /// as a single JSON-encoded preference value: [reason], the local time
  /// the decision was made, and, when the reminder was scheduled or shown,
  /// the local time it was (or will be) delivered.
  Future<void> _recordDecision(int id, String reason, {DateTime? next}) async {
    if (!decisionNotificationIds.contains(id)) return;
    final record = <String, String?>{
      'reason': reason,
      'at': _now().toLocal().toIso8601String(),
      'next': next?.toLocal().toIso8601String(),
    };
    await _prefs.setString('$_decisionKeyPrefix$id', jsonEncode(record));
  }

  Future<void> _cancelAlarm(int id) =>
      _alarmChannel.invokeMethod<void>('cancel', {'id': id});

  Future<void> _scheduleAlarm(int id, DateTime time) async {
    final int? count;
    try {
      count = await _alarmChannel.invokeMethod<int>('schedule', {
        'id': id,
        'time': time.millisecondsSinceEpoch,
      });
    } on PlatformException catch (error) {
      return _skip(id, error.code);
    } on MissingPluginException {
      return _skip(id, 'missing_plugin');
    }
    if (count == null) return _skip(id, 'already_pending');
    final pending = await _notifications.pendingNotificationRequests();
    ErrorLog.instance.trace(
      'reminder.schedule',
      'id=$id local=${time.toLocal()} pending=${count + pending.length}',
    );
    await _recordDecision(id, 'scheduled', next: time);
  }

  Future<void> deliverAlarm(int id, DateTime due) async {
    final now = _now();
    if (id == nightCheckId) {
      try {
        if (!await _hasUsageAccess()) return;
        await scheduleEvening();
        if (morningEnabled && now.hour < 12) {
          await _planMorningSummary(syncNight: true);
        }
      } finally {
        await _planNightCheck();
      }
      return;
    }
    if (id == stillAwakeNotificationId) {
      final start = due.subtract(eveningLeadTime);
      final window = SleepWindowPreference.read(_prefs);
      final current =
          now.difference(due) < eveningLeadTime &&
          (window == null || now.isBefore(window.boundsFor(start).ceiling));
      if (current &&
          enabled(ReminderKind.stillAwake) &&
          await _hasUsageAccess() &&
          await _alarmChannel.invokeMethod<bool>('isInteractive') == true &&
          !await _nightStarted(start, now) &&
          await _notificationsEnabled(_stillAwakeChannel)) {
        await _notifications.show(
          id,
          'עוד ער',
          'אם אתה עדיין ער, אולי הגיע הזמן להתכונן לשינה.',
          const NotificationDetails(android: _stillAwakeChannel),
        );
        await _recordDecision(id, 'sent', next: now);
      }
      await planStillAwake();
      return;
    }
    if (id == morningCheckId || id == missingNightNotificationId) {
      try {
        if (!await _hasUsageAccess()) return;
        await _nightRepository.syncFromUsageSource(
          _usageSource!,
          sensorSource: _sensorSource,
          lookbackDays: 1,
          now: due,
        );
        if (now.difference(due) >= const Duration(hours: 1)) return;
        await _planMorningSummary();
        await planStillAwake();
        if (id == missingNightNotificationId &&
            enabled(ReminderKind.missingNight) &&
            await _nightForMorning(due, completed: false) == null &&
            await _notificationsEnabled(_missingNightChannel)) {
          await _notifications.show(
            id,
            'הלילה לא זוהה',
            'פתח את שקט כדי לבדוק את נתוני השינה.',
            const NotificationDetails(android: _missingNightChannel),
          );
          await _recordDecision(id, 'sent', next: now);
        }
      } finally {
        await planMissingNight();
      }
    }
  }

  static String _scheduleTimeKey(int id) => 'reminder_schedule_time_$id';

  /// Whether the evening reminder is already due within
  /// [_reminderImminentGuard]: once it's this close, a detector decision
  /// must not take it away from the user.
  Future<bool> _reminderIsImminent(DateTime now) async {
    final scheduledMs = _prefs.getInt(_scheduleTimeKey(eveningNotificationId));
    if (scheduledMs == null) return false;
    final scheduled = DateTime.fromMillisecondsSinceEpoch(scheduledMs);
    final until = scheduled.difference(now);
    return !until.isNegative && until <= _reminderImminentGuard;
  }

  Future<bool> _schedule(
    int id,
    String title,
    String body,
    tz.TZDateTime time,
    AndroidNotificationDetails channel, {
    bool repeatDaily = false,
  }) async {
    try {
      final payload = '${channel.channelId}:${time.millisecondsSinceEpoch}';
      final pending = await _notifications.pendingNotificationRequests();
      if (pending.any(
        (request) => request.id == id && request.payload == payload,
      )) {
        await _skip(id, 'already_pending');
        return true;
      }
      await _notifications.zonedSchedule(
        id,
        title,
        body,
        time,
        NotificationDetails(android: channel),
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        matchDateTimeComponents: repeatDaily ? DateTimeComponents.time : null,
        payload: payload,
      );
    } on PlatformException catch (error) {
      ErrorLog.instance.trace(
        'reminder.schedule_failed',
        'id=$id local=$time error=${error.code}',
      );
      await _recordDecision(id, error.code);
      return false;
    } on MissingPluginException {
      await _skip(id, 'missing_plugin');
      return false;
    }
    await _prefs.setInt(_scheduleTimeKey(id), time.millisecondsSinceEpoch);
    await _recordDecision(
      id,
      'scheduled',
      next: DateTime.fromMillisecondsSinceEpoch(time.millisecondsSinceEpoch),
    );
    try {
      final pending = await _notifications.pendingNotificationRequests();
      ErrorLog.instance.trace(
        'reminder.schedule',
        'id=$id local=$time pending=${pending.length}',
      );
    } on PlatformException catch (error) {
      ErrorLog.instance.trace(
        'reminder.schedule',
        'id=$id local=$time pending_error=${error.code}',
      );
    }
    return true;
  }

  /// Looks for a completed sleep window in [events] (the same screen/keyguard
  /// events reported by the native usage-events channel) and, if one ended,
  /// treats the screen-on event that ended it as the day's first unlock,
  /// scheduling the morning summary via [onFirstUnlock]. A no-op if no night
  /// can be found in [events].
  Future<void> handleScreenEvents(List<ScreenEvent> events) async {
    final window = await _windowForEvents(events);
    if (window == null) {
      return _skip(
        morningNotificationId,
        events.isEmpty ? 'no_events' : 'no_unlock',
      );
    }
    await _clearEveningIfNightStarted(window.start, _now());
    await onFirstUnlock(window.observedEnd ?? window.end);
  }

  Future<SleepWindow?> _windowForEvents(List<ScreenEvent> events) async {
    if (events.isEmpty) return null;
    final preferredWindow = SleepWindowPreference.read(_prefs);
    return findSleepWindow(
      events,
      learnedBedtime: preferredWindow == null ? await _learnedBedtime() : null,
      preferredWindow: preferredWindow,
    );
  }

  /// Re-plans tonight's evening reminder against the latest learned
  /// bedtime. Intended to run once per day.
  Future<void> planNightly() => scheduleEvening();

  /// Re-establishes the scheduled evening reminder after the app process
  /// starts fresh or the device reboots, since Android drops exact alarms
  /// across both.
  Future<void> rescheduleOnStartOrBoot() => scheduleEvening();

  Future<tz.Location> _localTimeZone() async {
    if (!_tzDatabaseInitialized) {
      tz_data.initializeTimeZones();
      _tzDatabaseInitialized = true;
    }

    final tz.Location location;
    try {
      final zoneName = (await FlutterTimezone.getLocalTimezone()).identifier;
      location = tz.getLocation(zoneName);
    } on PlatformException {
      return _deviceOffsetLocation();
    } on MissingPluginException {
      return _deviceOffsetLocation();
    } on ArgumentError {
      return _deviceOffsetLocation();
    } on tz.LocationNotFoundException {
      return _deviceOffsetLocation();
    }
    await _prefs.setString(_lastTimeZoneKey, location.name);
    return location;
  }

  Future<tz.Location> _deviceOffsetLocation() async {
    final offset = _now().toLocal().timeZoneOffset;
    final hours = offset.abs().inHours.toString().padLeft(2, '0');
    final minutes = (offset.abs().inMinutes % 60).toString().padLeft(2, '0');
    // Android's ZoneId accepts a numeric offset, including half-hour zones.
    final name = "${offset.isNegative ? '-' : '+'}$hours:$minutes";
    ErrorLog.instance.trace(
      'reminder.timezone_fallback',
      'device_offset=$name',
    );
    await _prefs.setString(_lastTimeZoneKey, name);
    return tz.Location(name, [], [], [
      tz.TimeZone(offset.inMilliseconds, isDst: false, abbreviation: name),
    ]);
  }

  Duration _normalizeTimeOfDay(Duration timeOfDay) {
    const minutesPerDay = 24 * 60;
    final minutes = timeOfDay.inMinutes % minutesPerDay;
    return Duration(minutes: minutes < 0 ? minutes + minutesPerDay : minutes);
  }

  DateTime _nextOccurrence(Duration timeOfDay, {DateTime? after}) {
    final now = after ?? _now();
    var scheduled = DateTime(
      now.year,
      now.month,
      now.day,
      timeOfDay.inHours,
      timeOfDay.inMinutes.remainder(60),
    );
    if (!scheduled.isAfter(now)) {
      scheduled = DateTime(
        now.year,
        now.month,
        now.day + 1,
        timeOfDay.inHours,
        timeOfDay.inMinutes.remainder(60),
      );
    }
    return scheduled;
  }
}
