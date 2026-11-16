import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../data/night_repository.dart';
import 'models.dart';
import 'sleep_algorithm.dart';

/// Hebrew copy for the evening and morning sleep reminders.
class ReminderCopy {
  static const eveningTitle = 'כבר כמעט זמן לישון';
  static const eveningBody = 'עוד חצי שעה השעה שבה את/ה הולכ/ת לישון בדרך כלל. כבה את המסך ותן לעצמך להירדם.';
  static const morningTitle = 'בוקר טוב';

  static String morningBody(Duration sleepDuration) {
    final hours = sleepDuration.inHours;
    final minutes = sleepDuration.inMinutes.remainder(60);
    return 'ישנת הלילה $hours שעות ו-$minutes דקות.';
  }
}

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

  static const _permissionDenialMessage =
      'לא ניתן להפעיל את התזכורת בלי אישור להתראות ולהתראות מדויקות במכשיר.';

  /// Hebrew line explaining why the evening reminder could not be enabled,
  /// set when the user refuses the required permissions. Null otherwise.
  String? eveningPermissionDenialReason;

  static const fallbackBedtime = Duration(hours: 22, minutes: 45);
  static const eveningLeadTime = Duration(minutes: 30);
  static const snoozeDuration = Duration(minutes: 10);
  static const morningDelay = Duration(minutes: 20);
  static const lookbackDays = 14;
  static const minNightsForLearning = 3;

  static const _eveningChannel = AndroidNotificationDetails(
    'evening_reminder',
    'תזכורת שינה',
    importance: Importance.high,
    priority: Priority.high,
  );

  static const _morningChannel = AndroidNotificationDetails(
    'morning_summary',
    'סיכום שינה',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
  );

  bool get eveningEnabled => _prefs.getBool(_eveningEnabledKey) ?? true;

  bool get morningEnabled => _prefs.getBool(_morningEnabledKey) ?? true;

  /// Toggle backing settings expose to the user. Turning the evening
  /// reminder on requests the notification and exact-alarm permissions
  /// first; if the user refuses either, the toggle is left off and
  /// [eveningPermissionDenialReason] explains why in Hebrew.
  Future<void> setEveningEnabled(bool value) async {
    if (!value) {
      await _prefs.setBool(_eveningEnabledKey, false);
      await _notifications.cancel(eveningNotificationId);
      await _notifications.cancel(snoozeNotificationId);
      return;
    }

    final granted = await requestPermissions();
    if (!granted) {
      await _prefs.setBool(_eveningEnabledKey, false);
      eveningPermissionDenialReason = _permissionDenialMessage;
      return;
    }

    eveningPermissionDenialReason = null;
    await _prefs.setBool(_eveningEnabledKey, true);
    await scheduleEvening();
  }

  Future<void> setMorningEnabled(bool value) async {
    await _prefs.setBool(_morningEnabledKey, value);
    if (!value) {
      await _notifications.cancel(morningNotificationId);
    }
  }

  /// Whether the notification and exact-alarm permissions the evening
  /// reminder needs are already granted, without prompting the user.
  /// No-ops (returning true) on platforms without an Android implementation.
  Future<bool> hasPermissions() async {
    final android = _notifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return true;
    final notificationsEnabled = await android.areNotificationsEnabled() ?? false;
    final exactAlarmsEnabled = await android.canScheduleExactNotifications() ?? false;
    return notificationsEnabled && exactAlarmsEnabled;
  }

  /// Re-establishes the evening reminder from the stored preference without
  /// ever prompting the user: schedules it when already permitted, or turns
  /// it off and records [eveningPermissionDenialReason] when not. Intended
  /// for app start, where [setEveningEnabled]'s permission prompts would be
  /// unexpected.
  Future<void> restoreEvening() async {
    if (!eveningEnabled) return;
    if (await hasPermissions()) {
      eveningPermissionDenialReason = null;
      await scheduleEvening();
      return;
    }
    await _prefs.setBool(_eveningEnabledKey, false);
    eveningPermissionDenialReason = _permissionDenialMessage;
  }

  /// Requests the runtime permissions the reminders need: POST_NOTIFICATIONS
  /// (Android 13+) and the exact-alarm permission (Android 12+). Returns
  /// whether both were granted. No-ops (returning true) on platforms
  /// without an Android implementation.
  Future<bool> requestPermissions() async {
    final android = _notifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return true;
    final notificationsGranted = await android.requestNotificationsPermission() ?? false;
    final exactAlarmsGranted = await android.requestExactAlarmsPermission() ?? false;
    return notificationsGranted && exactAlarmsGranted;
  }

  /// The evening reminder's next scheduled time of day, formatted in
  /// Hebrew for display next to the settings toggle.
  Future<String> eveningReminderTimeLabel() async {
    final bedtime = await learnedBedtime();
    final reminderTimeOfDay = _normalizeTimeOfDay(bedtime - eveningLeadTime);
    final hours = reminderTimeOfDay.inHours.toString().padLeft(2, '0');
    final minutes = reminderTimeOfDay.inMinutes.remainder(60).toString().padLeft(2, '0');
    return 'התזכורת הבאה בשעה $hours:$minutes';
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
  Future<Duration> learnedBedtime() async {
    final since = DateTime.now().subtract(const Duration(days: lookbackDays));
    final nights = await _nightRepository.nightsSince(since);
    if (nights.length < minNightsForLearning) return fallbackBedtime;

    const minutesPerDay = 24 * 60;
    const noon = 12 * 60;

    final minutesOnNightAxis = nights.map((night) {
      final local = night.startUtc.toLocal();
      final minutesOfDay = local.hour * 60 + local.minute;
      return minutesOfDay < noon ? minutesOfDay + minutesPerDay : minutesOfDay;
    });
    final average = minutesOnNightAxis.reduce((a, b) => a + b) / nights.length;
    return _normalizeTimeOfDay(Duration(minutes: average.round()));
  }

  /// Schedules (or reschedules) the evening reminder for its next
  /// occurrence. A no-op when the user has disabled it.
  Future<void> scheduleEvening() async {
    await _ensureLocalTimeZone();
    await _notifications.cancel(eveningNotificationId);
    await _notifications.cancel(snoozeNotificationId);
    if (!eveningEnabled) return;

    final bedtime = await learnedBedtime();
    final reminderTimeOfDay = _normalizeTimeOfDay(bedtime - eveningLeadTime);

    await _notifications.zonedSchedule(
      eveningNotificationId,
      ReminderCopy.eveningTitle,
      ReminderCopy.eveningBody,
      _nextOccurrence(reminderTimeOfDay),
      const NotificationDetails(android: _eveningChannel),
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.time,
    );
  }

  /// Snoozes the evening reminder by [snoozeDuration], re-firing it once.
  Future<void> snoozeEvening() async {
    await _ensureLocalTimeZone();
    await _notifications.cancel(eveningNotificationId);
    await _notifications.zonedSchedule(
      snoozeNotificationId,
      ReminderCopy.eveningTitle,
      ReminderCopy.eveningBody,
      _toTz(DateTime.now().add(snoozeDuration)),
      const NotificationDetails(android: _eveningChannel),
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    );
  }

  /// Called with the timestamp of the day's first unlock. Schedules the
  /// morning summary [morningDelay] later, reporting the latest recorded
  /// night's duration. A no-op if already scheduled for this calendar day,
  /// if there is no recorded night yet, or if disabled by the user.
  Future<void> onFirstUnlock(DateTime unlockAt) async {
    if (!morningEnabled) return;
    await _ensureLocalTimeZone();

    final dayKey = DateTime(unlockAt.year, unlockAt.month, unlockAt.day).toIso8601String();
    if (_prefs.getString(_lastMorningDateKey) == dayKey) return;

    final latest = await _nightRepository.latestNight();
    if (latest == null) return;

    await _prefs.setString(_lastMorningDateKey, dayKey);
    await _notifications.zonedSchedule(
      morningNotificationId,
      ReminderCopy.morningTitle,
      ReminderCopy.morningBody(latest.duration),
      _toTz(unlockAt.add(morningDelay)),
      const NotificationDetails(android: _morningChannel),
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    );
  }

  /// Looks for a completed sleep window in [events] (the same screen/keyguard
  /// events reported by the native usage-events channel) and, if one ended,
  /// treats the screen-on event that ended it as the day's first unlock,
  /// scheduling the morning summary via [onFirstUnlock]. A no-op if no night
  /// can be found in [events].
  Future<void> handleScreenEvents(List<ScreenEvent> events) async {
    final window = findSleepWindow(events);
    if (window == null) return;
    await onFirstUnlock(window.end);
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
