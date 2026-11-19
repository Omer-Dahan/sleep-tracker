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
import 'sleep_algorithm.dart';
import 'sleep_window_preference.dart';

/// Hebrew copy for the evening and morning sleep reminders.
class ReminderCopy {
  static const eveningTitle = 'כבר כמעט זמן לישון';
  static const eveningBody =
      'עוד חצי שעה השעה שבה את/ה הולכ/ת לישון בדרך כלל. כבה את המסך ותן לעצמך להירדם.';
  static const morningTitle = 'בוקר טוב';

  static String morningBody(Duration sleepDuration) {
    final hours = sleepDuration.inHours;
    final minutes = sleepDuration.inMinutes.remainder(60);
    return 'ישנת הלילה $hours שעות ו-$minutes דקות.';
  }
}

enum ReminderState {
  off,
  scheduled,
  unscheduled,
  notificationsDisabled,
  exactAlarmDenied,
  unavailable,
}

typedef ReminderStatus = ({ReminderState state, DateTime? time});

enum TestNotificationResult { sent, notificationsDisabled, failed }

/// Plans and schedules the evening bedtime reminder and the morning sleep
/// summary, learning the evening reminder's time from recent nights.
///
/// The evening reminder fires at the learned average bedtime (over the last
/// [lookbackDays] nights, once at least [minNightsForLearning] are on
/// record) minus [eveningLeadTime], falling back to [fallbackBedtime] minus
/// [eveningLeadTime] otherwise. The morning summary fires [morningDelay]
/// after the day's first unlock and reports the previous night's duration.
class ReminderPlanner {
  ReminderPlanner({
    required NightRepository nightRepository,
    required FlutterLocalNotificationsPlugin notifications,
    required SharedPreferences prefs,
  })  : _nightRepository = nightRepository, // ignore: prefer_initializing_formals
        _notifications = notifications, // ignore: prefer_initializing_formals
        _prefs = prefs; // ignore: prefer_initializing_formals

  final NightRepository _nightRepository;
  final FlutterLocalNotificationsPlugin _notifications;
  final SharedPreferences _prefs;

  static const eveningNotificationId = 1001;
  static const morningNotificationId = 1002;
  static const snoozeNotificationId = 1003;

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
  static const snoozeDuration = Duration(minutes: 10);
  static const morningDelay = Duration(minutes: 20);
  static const lookbackDays = bedtimeLookbackDays;
  static const minNightsForLearning = minNightsForBedtime;

  static const _eveningChannel = AndroidNotificationDetails(
    'evening_reminder',
    'תזכורת שינה',
    icon: 'ic_notification',
    importance: Importance.high,
    priority: Priority.high,
  );

  static const _morningChannel = AndroidNotificationDetails(
    'morning_summary',
    'סיכום שינה',
    icon: 'ic_notification',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
  );

  bool get eveningEnabled => _prefs.getBool(_eveningEnabledKey) ?? true;

  bool get morningEnabled => _prefs.getBool(_morningEnabledKey) ?? true;

  Future<void> setEveningEnabled(bool value) async {
    await _prefs.setBool(_eveningEnabledKey, value);
    await scheduleEvening();
  }

  Future<void> setMorningEnabled(bool value) async {
    await _prefs.setBool(_morningEnabledKey, value);
    if (!value) {
      await _notifications.cancel(morningNotificationId);
      await _prefs.remove(_lastMorningDateKey);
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

  Future<ReminderStatus> status({required bool morning}) async {
    if (!(morning ? morningEnabled : eveningEnabled)) {
      return (state: ReminderState.off, time: null);
    }
    try {
      final blocked = await _blockedBy(
        morning ? _morningChannel : _eveningChannel,
      );
      if (blocked != null) return (state: blocked, time: null);

      final pending = await _notifications.pendingNotificationRequests();
      for (final id
          in morning
              ? [morningNotificationId]
              : [snoozeNotificationId, eveningNotificationId]) {
        if (!pending.any((request) => request.id == id)) continue;
        final saved = _prefs.getInt(_scheduleTimeKey(id));
        if (saved == null) continue;
        var time = DateTime.fromMillisecondsSinceEpoch(saved);
        if (id == eveningNotificationId) {
          final now = DateTime.now();
          time = DateTime(now.year, now.month, now.day, time.hour, time.minute);
          if (!time.isAfter(now)) {
            time = DateTime(
              now.year,
              now.month,
              now.day + 1,
              time.hour,
              time.minute,
            );
          }
        }
        if (time.isAfter(DateTime.now())) {
          return (state: ReminderState.scheduled, time: time);
        }
      }
      return (state: ReminderState.unscheduled, time: null);
    } on PlatformException catch (error) {
      ErrorLog.instance.trace('reminder.status_failed', error.code);
      return (state: ReminderState.unavailable, time: null);
    } on MissingPluginException {
      return (state: ReminderState.unavailable, time: null);
    }
  }

  Future<void> restoreEvening() async {
    if (eveningEnabled) await scheduleEvening();
  }

  Future<void> openSystemSettings(ReminderState state) async {
    final method = switch (state) {
      ReminderState.notificationsDisabled => 'openNotificationSettings',
      ReminderState.exactAlarmDenied => 'openExactAlarmSettings',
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
        const NotificationDetails(android: _eveningChannel),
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
    final since = DateTime.now().subtract(const Duration(days: lookbackDays));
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
    await _notifications.cancel(eveningNotificationId);
    await _notifications.cancel(snoozeNotificationId);
    if (!eveningEnabled || await _blockedBy(_eveningChannel) != null) return;

    await _ensureLocalTimeZone();
    final reminderTimeOfDay = await eveningReminderTime;

    await _schedule(
      eveningNotificationId,
      ReminderCopy.eveningTitle,
      ReminderCopy.eveningBody,
      _nextOccurrence(reminderTimeOfDay),
      _eveningChannel,
      repeatDaily: true,
    );
  }

  /// Snoozes the evening reminder by [snoozeDuration], re-firing it once.
  Future<void> snoozeEvening() async {
    if (!eveningEnabled || await _blockedBy(_eveningChannel) != null) return;
    await _ensureLocalTimeZone();
    await _notifications.cancel(eveningNotificationId);
    await _schedule(
      snoozeNotificationId,
      ReminderCopy.eveningTitle,
      ReminderCopy.eveningBody,
      _toTz(DateTime.now().add(snoozeDuration)),
      _eveningChannel,
    );
  }

  /// Called with the timestamp of the day's first unlock. Schedules the
  /// morning summary [morningDelay] later, reporting the latest recorded
  /// night's duration. A no-op if already scheduled for this calendar day,
  /// if there is no recorded night yet, or if disabled by the user.
  Future<void> onFirstUnlock(DateTime unlockAt) async {
    final scheduledAt = unlockAt.add(morningDelay);
    if (!morningEnabled || await _blockedBy(_morningChannel) != null) return;
    await _ensureLocalTimeZone();

    final dayKey = DateTime(
      unlockAt.year,
      unlockAt.month,
      unlockAt.day,
    ).toIso8601String();
    if (_prefs.getString(_lastMorningDateKey) == dayKey) return;

    final latest = await _nightRepository.latestNight();
    if (latest == null) return;

    final scheduled = await _schedule(
      morningNotificationId,
      ReminderCopy.morningTitle,
      ReminderCopy.morningBody(latest.duration),
      _toTz(scheduledAt),
      _morningChannel,
    );
    if (scheduled) await _prefs.setString(_lastMorningDateKey, dayKey);
  }

  static String _scheduleTimeKey(int id) => 'reminder_schedule_time_$id';

  Future<bool> _schedule(
    int id,
    String title,
    String body,
    tz.TZDateTime time,
    AndroidNotificationDetails channel, {
    bool repeatDaily = false,
  }) async {
    try {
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
      );
    } on PlatformException catch (error) {
      ErrorLog.instance.trace(
        'reminder.schedule_failed',
        'id=$id local=$time error=${error.code}',
      );
      return false;
    }
    await _prefs.setInt(_scheduleTimeKey(id), time.millisecondsSinceEpoch);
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
    if (events.isEmpty) return;
    final preferredWindow = SleepWindowPreference.read(_prefs);
    final window = findSleepWindow(
      events,
      learnedBedtime: preferredWindow == null ? await _learnedBedtime() : null,
      preferredWindow: preferredWindow,
    );
    if (window == null) return;
    await onFirstUnlock(window.observedEnd ?? window.end);
  }

  /// Re-plans tonight's evening reminder against the latest learned
  /// bedtime. Intended to run once per day.
  Future<void> planNightly() => scheduleEvening();

  /// Re-establishes the scheduled evening reminder after the app process
  /// starts fresh or the device reboots, since Android drops exact alarms
  /// across both.
  Future<void> rescheduleOnStartOrBoot() => scheduleEvening();

  /// Loads the timezone database (once) and points [tz.local] at the
  /// device's current IANA zone, so repeating schedules are matched against
  /// local wall-clock time and survive DST transitions instead of drifting
  /// by the DST offset. Falls back to UTC if the platform can't report a
  /// zone (e.g. in tests, where the native channel isn't mocked).
  Future<void> _ensureLocalTimeZone() async {
    if (!_tzDatabaseInitialized) {
      tz_data.initializeTimeZones();
      _tzDatabaseInitialized = true;
    }

    String zoneName;
    try {
      zoneName = (await FlutterTimezone.getLocalTimezone()).identifier;
    } catch (_) {
      zoneName = 'UTC';
    }

    try {
      tz.setLocalLocation(tz.getLocation(zoneName));
    } catch (_) {
      tz.setLocalLocation(tz.UTC);
    }
    await _prefs.setString(_lastTimeZoneKey, zoneName);
  }

  tz.TZDateTime _toTz(DateTime local) => tz.TZDateTime.from(local, tz.local);

  Duration _normalizeTimeOfDay(Duration timeOfDay) {
    const minutesPerDay = 24 * 60;
    final minutes = timeOfDay.inMinutes % minutesPerDay;
    return Duration(minutes: minutes < 0 ? minutes + minutesPerDay : minutes);
  }

  tz.TZDateTime _nextOccurrence(Duration timeOfDay) {
    final now = DateTime.now();
    var scheduled = DateTime(
      now.year,
      now.month,
      now.day,
      timeOfDay.inHours,
      timeOfDay.inMinutes.remainder(60),
    );
    if (!scheduled.isAfter(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return _toTz(scheduled);
  }
}
