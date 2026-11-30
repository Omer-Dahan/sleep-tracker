<div align="center">

<br>

### Sheket (Sleep Tracker)
**Offline-first Android sleep and nap tracker built with Flutter.**<br>
Infers overnight sleep from Android screen usage events, optionally corroborates windows with Activity Recognition motion data, and stores all history locally on the device with no network permissions.

<br>

<a href="#-quick-start"><img src="https://img.shields.io/badge/Quick_Start-06B6D4?style=for-the-badge" alt="Quick Start"></a>
<a href="#-features"><img src="https://img.shields.io/badge/Features-D98324?style=for-the-badge" alt="Features"></a>
<a href="#-architecture"><img src="https://img.shields.io/badge/Architecture-0D1117?style=for-the-badge" alt="Architecture"></a>
<a href="#-privacy--permissions"><img src="https://img.shields.io/badge/Privacy_%26_Permissions-22C55E?style=for-the-badge" alt="Privacy and Permissions"></a>

<br><br>

![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?style=flat-square&logo=dart&logoColor=white)
![Platform](https://img.shields.io/badge/Android-minSdk_26-3DDC84?style=flat-square&logo=android&logoColor=white)
![UI](https://img.shields.io/badge/UI-Hebrew_RTL-4A5568?style=flat-square)
![Network](https://img.shields.io/badge/Network-Offline_Only-2F855A?style=flat-square)

</div>

---

## 📑 Table of Contents

<table>
<tr>
<td valign="top" width="33%">

**Getting Started**
- [✨ Features](#-features)
- [🧠 Architecture](#-architecture)
- [🚀 Quick Start](#-quick-start)
- [📱 App Workflow](#-app-workflow)

</td>
<td valign="top" width="33%">

**Privacy & Storage**
- [🔒 Privacy & Permissions](#-privacy--permissions)
- [💾 State Storage](#-state-storage)
- [🧱 Project Structure](#-project-structure)
- [🔧 Configuration Matrix](#-configuration-matrix)

</td>
<td valign="top" width="33%">

**Reference**
- [💡 Design Decisions](#-design-decisions--reliability)
- [⚠️ Known Limitations](#️-known-limitations)
- [📜 Rights & Status](#-rights--status)

</td>
</tr>
</table>

---

## ✨ Features

<table>
<tr>
<td width="33%" valign="top">

### 🌙 Screen-Off Sleep Detection
Reads `UsageEvents` (`SCREEN_NON_INTERACTIVE`, `SCREEN_INTERACTIVE`, `DEVICE_SHUTDOWN`) on a noon-to-noon axis via `findSleepWindow`. Splits windows only on screen-on stretches of 20+ minutes and requires at least 3 hours of sleep starting between 20:00 and 04:00 (or inside a custom sleep window).

</td>
<td width="33%" valign="top">

### 🏃 Motion Corroboration & Veto
Optionally registers for Android Activity Recognition Sleep API broadcasts (`SleepSegmentEvent`, `SleepClassifyEvent`) stored in `sensor_events`. `sensorMotionInWindow` rejects candidate windows when less than 50% is still, and `corroborateNight` marks support at >= 60% overlap and >= 0.5 mean confidence.

</td>
<td width="33%" valign="top">

### ✏️ Manual Night Editing & Breaks
Tap a recorded night to open `NightScreen` and drag bedtime or wake handles on the timeline. Add or remove `NightBreak` awake intervals, mark nights as `corrected` so automatic scans never overwrite them, and feed corrections into `offset_start_minutes` / `offset_end_minutes`.

</td>
</tr>
<tr>
<td width="33%" valign="top">

### ⏰ Adaptive Wake Alarm
`ClockAlarm` computes a wake target from observed or learned/preferred bedtime plus a target sleep duration (`420` to `600` minutes, default `480`), capped at `latestMinute` (default `09:00`). Arms via `AlarmClock.ACTION_SET_ALARM` or falls back to `AlarmManager.setAlarmClock`.

</td>
<td width="33%" valign="top">

### ⏱️ Nap Timer & Full-Screen Alarm
Dedicated `NapScreen` with editable presets (5 to 180 minutes in 5-minute steps, max 24-char names) and a live countdown stored in the `naps` table. `NapAlarm` schedules `AlarmManager.setAlarmClock` and wakes the lock screen with an escalating ringtone and 5-minute snooze.

</td>
<td width="33%" valign="top">

### 🔔 Smart Sleep Reminders
`ReminderPlanner` schedules evening bedtime reminders (30 min before learned or configured bedtime) with a 15-minute snooze action, still-awake follow-ups, morning sleep summaries (20 min after wake between 05:00 and 12:00), and missing-night checks.

</td>
</tr>
<tr>
<td width="33%" valign="top">

### 📊 Charts & Sleep Insights
`ChartsScreen` renders 7-day and 30-day sleep duration trends, bedtime-vs-duration scatter plots, and overlaid nap markers. `TodayScreen` surfaces one curated card from `healthCards` after at least 3 nights, citing AASM/SRS and peer-reviewed sleep research.

</td>
<td width="33%" valign="top">

### ❤️ Opt-In Health Connect Sync
Off by default (`health_write_enabled = false`). When enabled in Settings, `HealthWriter` requests `WRITE_SLEEP` and backfills `SleepSessionRecord` entries to Android Health Connect; `NightCaptureWorker` also writes newly detected nights every 6 hours if permission is granted.

</td>
<td width="33%" valign="top">

### 📤 CSV & Diagnostic Export
Export nights and naps as a UTF-8 CSV (`sheket_nights.csv`) via Android's share sheet using `encodeNightsCsv` and `encodeNapsCsv`. Export `sheket_trace.log` (up to 500 ring-buffered lines) and `sheket_native_errors.txt` only when manually triggered in Settings.

</td>
</tr>
</table>

---

## 🧠 Architecture

Sheket splits UI, detection algorithms, and persistence in Dart (`lib/`) from Android system integrations in Kotlin (`android/app/src/main/kotlin/com/omer/sheket/`). Both sides communicate over dedicated `MethodChannel` bridges (`sheket/usage`, `sheket/sensors`, `sheket/health`, `sheket/reminders`, `sheket/reminder_alarms`, `sheket/diagnostics`, `com.omer.sheket/alarm`, `com.omer.sheket/nap_alarm` plus legacy `sheket/nap_timer`) and share a single local SQLite database file (`sheket.db`).

```text
Android UsageStatsManager (UsageEventsReader.kt)
  │  MethodChannel('sheket/usage')
  ▼
PlatformUsageSource (lib/core/usage_source.dart)
  │  ScreenEvent list (noon-to-noon day window)
  ▼
findSleepWindow + countAwakenings (lib/core/sleep_algorithm.dart, lib/data/night_repository.dart)
  │  Optional motion veto via sensorMotionInWindow (lib/core/sensor_motion.dart)
  ▼
SqfliteNightRepository -> sheket.db (nights, segments, night_breaks)
  │
  ├──► TodayScreen / ChartsScreen / NightScreen (lib/ui/screens/)
  ├──► ReminderPlanner & ClockAlarm (lib/core/reminder_planner.dart, clock_alarm.dart)
  └──► HealthWriter -> Android Health Connect (only if user opted in)
```

---

## 🚀 Quick Start

### Prerequisites

- Flutter SDK matching Dart `^3.13.0` (verified with Flutter 3.47.0 / Dart 3.13.0)
- Android SDK (`minSdk 26`, Java 17) and an Android device or emulator (no `ios/` project exists in this repository)
- Optional for demo mode without Usage Access permission: pass `--dart-define=SEED_DEMO=true` to seed 21 in-memory demo nights via `seedDemoData`

### Build and Run

```bash
git clone https://github.com/Omer-Dahan/sleep-tracker.git
cd sleep-tracker
flutter pub get

# Static analysis and unit/widget tests
flutter analyze
flutter test

# Run on a connected Android device or emulator
flutter run

# Or run with 21 seeded in-memory demo nights (no Usage Access required)
flutter run --dart-define=SEED_DEMO=true

# Build a release APK (currently signed with debug keys in android/app/build.gradle.kts)
flutter build apk --release
```

---

## 📱 App Workflow

1. **Onboarding Gates (`lib/ui/screens/permission_screen.dart`):** On first launch, `UsagePermissionGate` explains why Android Usage Access is needed and opens system Usage Access settings; `ReminderPermissionGate` requests notification permission once before mounting the main navigation shell.
2. **Today (`lib/ui/screens/today_screen.dart`):** Displays last night's sleep duration, bedtime, wake time, awakenings, and optional sensor corroboration badge, plus a manual "Scan now" trigger, a 7-day summary bar strip, today's naps, and one curated sleep-habit card.
3. **Night Detail (`lib/ui/screens/night_screen.dart`):** Shows the screen-off segments across the night timeline, lets the user drag start/end handles to correct boundaries, and allows adding or deleting `NightBreak` awake periods.
4. **Charts (`lib/ui/screens/charts_screen.dart`):** Switches between Week and Month ranges with an average duration summary, per-night bar chart, bedtime-vs-duration scatter plot, and nap markers.
5. **Naps (`lib/ui/screens/nap_screen.dart`):** Lets the user pick or customize quick nap presets, start a countdown timer backed by `NapAlarm`, add 5 minutes while ringing or running, cancel with confirmation, and view recent naps.
6. **Settings (`lib/ui/screens/settings_screen.dart`):** Configures permissions, Health Connect opt-in, motion sensor corroboration, custom sleep window bounds, evening/morning reminders, wake alarm target/latest cap, nap defaults and escalating sound, theme/accent/font/text-size appearance, CSV export, and diagnostics export.

---

## 🔒 Privacy & Permissions

Sheket is built to keep all personal sleep data on the device:

- **Zero network access:** `android/app/src/main/AndroidManifest.xml` explicitly removes both `android.permission.INTERNET` and `android.permission.ACCESS_NETWORK_STATE` using `tools:node="remove"`.
- **No cloud backup:** `android:allowBackup="false"` and `android:fullBackupContent="false"` are set in `AndroidManifest.xml` so Android Auto Backup does not upload app databases or preferences.
- **No remote servers or telemetry:** No analytics SDKs, crash reporters, or HTTP clients exist in `pubspec.yaml` or `android/app/build.gradle.kts`.
- **User-initiated sharing only:** Data leaves the app only when you explicitly opt in to Android Health Connect (`WRITE_SLEEP`) or manually trigger the Android share sheet for CSV export or diagnostic logs.

### Android Permissions Used

| Permission | Required | Purpose in Code |
|---|---|---|
| `android.permission.PACKAGE_USAGE_STATS` | Yes (core detection) | Reads screen interactive/non-interactive, keyguard, user interaction, and shutdown timestamps via `UsageStatsManager` (`UsageEventsReader.kt`); does not read app content |
| `android.permission.POST_NOTIFICATIONS` | Optional (reminders/alarms) | Posts bedtime reminders, morning summaries, and alarm notifications (`ReminderPlanner`, `ClockAlarm`, `NapAlarm`) |
| `android.permission.SCHEDULE_EXACT_ALARM` / `USE_EXACT_ALARM` | Optional (timers/alarms) | Triggers nap alarms, wake alarms, and reminder alarms on schedule (`AlarmManager.setAlarmClock` / `setExactAndAllowWhileIdle`) |
| `android.permission.USE_FULL_SCREEN_INTENT` | Optional (nap lock-screen) | Displays `NapAlarmActivity` over the lock screen when a nap timer rings (`NapAlarm.kt`) |
| `com.android.alarm.permission.SET_ALARM` | Optional (system clock) | Attempts to arm the wake alarm in the device's system Clock app before falling back to `AlarmManager` (`ClockAlarm.kt`) |
| `android.permission.RECEIVE_BOOT_COMPLETED` | Automatic | Re-schedules reminders, wake alarms, and nap alarms after device reboot (`BootCompletedReceiver.kt`) |
| `android.permission.ACTIVITY_RECOGNITION` | Opt-in | Registers for Google Play Services Sleep API broadcasts (`SleepSegmentEvent` / `SleepClassifyEvent`) when motion corroboration is enabled (`MainActivity.kt`, `SleepSensorReceiver.kt`) |
| `android.permission.health.WRITE_SLEEP` | Opt-in | Writes `SleepSessionRecord` entries to Health Connect only after the user enables Health Connect sync (`HealthWriter.dart`, `MainActivity.kt`, `NightCaptureWorker.kt`) |

---

## 💾 State Storage

All persistent state resides locally in the app sandbox:

- **SQLite database (`sheket.db`, schema v6 in `lib/data/night_repository.dart`):**
  - `nights`: detected or user-corrected sleep records keyed by unique `sleep_date` (`YYYY-MM-DD`, noon-to-noon), plus `awakenings`, `corrected`, and optional sensor corroboration columns (`sensor_supported`, `sensor_confidence`, `sensor_conflict`).
  - `segments`: raw screen-off `NightSegment` spans linked to `nights(id)` with `ON DELETE CASCADE`.
  - `night_breaks`: user-entered awake breaks (`NightBreak`) inside a night.
  - `naps`: individual nap timer runs (`start_utc`, `planned_minutes`, `ring_utc`, `ended_utc`, `status`, `preset_name`).
  - `sensor_events`: created natively by `SensorEventsDatabase.kt` inside `sheket.db` to store raw `sleep_segment` and `sleep_classify` rows; pruned after 30 days (`sensorEventRetention`) by `NightRepository.pruneLocalData`.
- **Preferences (`SharedPreferences`):** Stores appearance choices, custom sleep window, reminder toggles and last decision traces, Health Connect opt-in/sync state, wake alarm settings, nap presets, and learned correction offsets. Native `SharedPreferences` files (`sheket_night_capture`, `wake_alarm`, `nap_alarm`, `reminder_alarms`) track background capture timestamps and active alarm state.
- **Local trace files (`getApplicationSupportDirectory`):** `ErrorLog` keeps up to 500 lines in `sheket_trace.log`; `NativeCrashHandler` and `NativeErrorLog` store local native errors for optional export (`sheket_native_errors.txt`).
- **Background WorkManager job:** `SleepCaptureScheduler.kt` schedules `NightCaptureWorker` every 6 hours (15-minute flex, `requiresBatteryNotLow = true`) to scan new usage events and write to Health Connect if granted.

---

## 🧱 Project Structure

```text
sleep-tracker/
├── android/
│   └── app/src/main/
│       ├── AndroidManifest.xml                  # Permissions, receivers, INTERNET/NETWORK removal
│       ├── build.gradle.kts                     # minSdk 26, Health Connect, WorkManager, Play Services Location
│       └── kotlin/com/omer/sheket/
│           ├── MainActivity.kt                  # MethodChannels, Health Connect & Sleep API permission flows
│           ├── UsageEventsReader.kt             # UsageStatsManager screen/keyguard event queries
│           ├── SleepAlgorithm.kt                # Native port of findSleepWindow for background worker
│           ├── NightCaptureWorker.kt            # 6-hour WorkManager job + optional Health Connect write
│           ├── SleepCaptureScheduler.kt         # Periodic WorkManager registration
│           ├── SleepSensorReceiver.kt           # BroadcastReceiver for Sleep API events
│           ├── SensorEventsDatabase.kt          # Writes sensor_events table in sheket.db
│           ├── ClockAlarm.kt                    # Wake alarm via Clock app or AlarmManager
│           ├── NapAlarm.kt                      # Nap countdown alarm + full-screen ringing activity
│           ├── ReminderAlarms.kt                # Background Flutter engine alarm delivery for reminders
│           ├── BootCompletedReceiver.kt         # Restores alarms after reboot
│           ├── NativeCrashHandler.kt            # Local uncaught native crash recorder
│           └── NativeErrorLog.kt                # Local native error log buffer
├── assets/
│   ├── fonts/                                   # FrankRuhlLibre & Heebo variable fonts
│   └── icon/                                    # Adaptive launcher icon sources
├── lib/
│   ├── main.dart                                # App entry point + background reminder entry point
│   ├── app.dart                                 # RTL Hebrew MaterialApp, theme scheduler, nav shell
│   ├── core/
│   │   ├── sleep_algorithm.dart                 # findSleepWindow, trimSleepWindow, withinStartBracket
│   │   ├── sensor_source.dart                   # PlatformSensorSource + corroborateNight
│   │   ├── sensor_motion.dart                   # sensorMotionInWindow motion veto logic
│   │   ├── usage_source.dart                    # PlatformUsageSource + FakeUsageSource
│   │   ├── learned_bedtime.dart                 # 14-day noon-axis bedtime average (min 3 nights)
│   │   ├── sleep_window_preference.dart         # Custom sleep window floor/ceiling model
│   │   ├── clock_alarm.dart                     # Adaptive wake alarm controller
│   │   ├── reminder_planner.dart                # Evening, snooze, still-awake, morning, missing-night logic
│   │   ├── health_writer.dart                   # Opt-in Health Connect WRITE_SLEEP bridge
│   │   ├── health_cards.dart                    # Curated, sourced sleep tips catalog
│   │   ├── health_card_selection.dart           # Rule-based daily card selector
│   │   ├── nap.dart & nap_presets.dart          # Nap model and editable preset store
│   │   ├── appearance_preferences.dart          # Light/dark/scheduled mode, accent, font, text scale
│   │   └── error_log.dart                       # Local 500-line trace ring buffer + export helper
│   ├── data/
│   │   ├── night_repository.dart                # SheketDatabase (SQLite v6), sync, pruning, repositories
│   │   ├── night_csv.dart                       # CSV serializer for nights, breaks, and naps
│   │   └── demo_seed.dart                       # SEED_DEMO 21-night in-memory dataset
│   └── ui/
│       ├── strings.dart                         # Hebrew UI copy
│       ├── theme/                               # AppTheme, tokens, motion curves/durations
│       ├── widgets/                             # HealthCardsSection, TimeWheelSheet, PressScale
│       └── screens/                             # Today, Charts, Night, Nap, Settings, Permission gates
├── test/                                        # Unit, widget, database, and golden frame tests
└── pubspec.yaml                                 # App version 1.3.10+32, Dart ^3.13.0, dependencies
```

---

## 🔧 Configuration Matrix

Settings are stored locally via `SharedPreferences` or passed at build time with `--dart-define`:

| Key / Flag | Group | What it does | Effective Default |
|---|---|---|---|
| `SEED_DEMO` (`--dart-define`) | Build | Uses `InMemoryNightRepository` and `InMemoryNapRepository` seeded with 21 demo nights (`lib/data/demo_seed.dart`) | `false` |
| `sleep_window_minutes` | Detection | Optional `[startMinute, endMinute]` overriding automatic bedtime learning (`SleepWindowPreference`) | Unset (auto: 21:00 fallback or 14-day average minus 60m) |
| `offset_start_minutes` / `offset_end_minutes` | Detection | Learned correction shift updated after 3 consecutive manual edits (`CorrectionTracker`) | `0` / `0` |
| `sensor_corroboration_enabled` | Sensors | Enables `ACTIVITY_RECOGNITION` Sleep API corroboration and motion rejection (`NightRepository`) | `false` |
| `health_write_enabled` | Health Connect | Enables opt-in `SleepSessionRecord` writes to Health Connect (`HealthWriter`) | `false` |
| `clock_alarm_enabled` | Wake Alarm | Arms adaptive wake alarm during evening/manual refresh (`ClockAlarm`) | `true` |
| `clock_alarm_sleep_minutes` | Wake Alarm | Target sleep duration in minutes (`420` to `600` in 30m steps) | `480` (8 hours) |
| `clock_alarm_latest_minute` | Wake Alarm | Hard wake-time ceiling as minute of day (`ClockAlarm`) | `540` (09:00) |
| `reminder_evening_enabled` / `reminder_morning_enabled` | Reminders | Toggles bedtime pre-reminder and morning summary notifications (`ReminderPlanner`) | `true` / `true` |
| `nap_last_minutes` | Naps | Default/last selected nap duration in minutes (`loadNapLastMinutes`) | `20` (first default preset) |
| `nap_presets` | Naps | JSON list of `{name, minutes}` presets (`NapPresetStore`) | 4 Hebrew presets (`20, 30, 45, 90` min) |
| `nap_escalating_sound` | Naps | Ramps nap alarm ringtone volume over time (`SettingsScreen` / `NapAlarm`) | `true` |
| `appearance_mode` | Appearance | `light`, `dark`, or `scheduled` (light 07:00 to 21:00) (`AppearancePreferences`) | `light` |
| `appearance_accent` | Appearance | Accent palette (`terracotta`, `pine`, `charcoal`) | `terracotta` |
| `appearance_headline` | Appearance | Heading font (`frankRuhlLibre` or `heebo`) | `frankRuhlLibre` |
| `appearance_text_size` | Appearance | Text scale factor (`small` 0.9, `normal` 1.0, `large` 1.15) | `normal` |

---

## 💡 Design Decisions / Reliability

- **Noon-to-noon sleep axis (`sleepDateKey`):** Dates roll over at 12:00 local time instead of midnight, so a sleep window starting at 23:30 and one starting at 00:45 on the next night map cleanly without splitting around 00:00.
- **Manual edits stay protected:** Once a night is marked `corrected`, `syncFromUsageSource` passes `overwriteCorrected: false` and never replaces the user's edited start, end, or `NightBreak` intervals.
- **Single shared SQLite handle (`SheketDatabase`):** Because `sqflite` returns the same underlying `Database` instance per file path, `SheketDatabase.run` shares one handle across repositories and `PlatformSensorSource`, reopening once automatically if a `DatabaseException` reports a closed handle.
- **Native background capture without foreground service:** `NightCaptureWorker` calls `UsageEventsReader.hasAnyEvents` first to exit early on idle periods and runs every 6 hours with `requiresBatteryNotLow = true` instead of holding a persistent foreground service.
- **One-shot native replies (`OneShotResult`):** `MainActivity.kt` wraps Health Connect and Activity Recognition permission callbacks in an `AtomicBoolean`-guarded responder so cancelled or destroyed activities never crash or hang Flutter's `MethodChannel`.

---

## ⚠️ Known Limitations

- **Android only:** No `ios/` directory or iOS platform channel implementation exists (`pubspec.yaml` also disables iOS icon/splash generation). `UsageStatsManager`, Health Connect, and Google Play Services Sleep API are Android-only.
- **Hebrew RTL UI only:** `MaterialApp` locks `locale` to `Locale('he')` and wraps the app in `TextDirection.rtl` (`lib/app.dart`).
- **Phone-proxy sleep inference:** Without a wearable, detection relies on screen-off intervals (`PACKAGE_USAGE_STATS`) and optional phone motion (`ACTIVITY_RECOGNITION`). Leaving the screen playing video or putting the phone down while awake can skew results until manually edited.
- **Release signing placeholder:** `android/app/build.gradle.kts` currently sets `signingConfig = signingConfigs.getByName("debug")` on the `release` build type. Configure a local `key.properties` and release keystore (both gitignored) before publishing a signed APK/AAB.
- **No open-source grant file yet:** `pubspec.yaml` declares `publish_to: 'none'` and all rights currently remain with the owner.

---

## 📜 Rights & Status

No open-source grant file is currently included in this repository, and `pubspec.yaml` sets `publish_to: 'none'`. All rights remain with the repository owner unless an explicit grant file is added.
