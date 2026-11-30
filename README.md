<div align="center">

<br>

### Sheket (שקט) - Offline Android Sleep Tracker
**Zero-network Android sleep detector built from screen-event telemetry, optional motion corroboration, and local SQLite storage.**<br>
Sheket infers overnight sleep from Android screen and keyguard usage events, lets you refine timelines manually, schedules smart wake alarms and power-nap timers, and keeps every byte on your device with internet permissions explicitly stripped.

<br>

<a href="#-quick-start"><img src="https://img.shields.io/badge/🚀_Quick_Start-06B6D4?style=for-the-badge&logoColor=white" alt="Quick Start"></a>
<a href="#-features"><img src="https://img.shields.io/badge/✨_Features-D98324?style=for-the-badge&logoColor=white" alt="Features"></a>
<a href="#-architecture"><img src="https://img.shields.io/badge/🧠_Architecture-0D1117?style=for-the-badge&logoColor=white" alt="Architecture"></a>
<a href="#️-permissions--privacy"><img src="https://img.shields.io/badge/🛡️_Privacy-22C55E?style=for-the-badge&logoColor=white" alt="Permissions and Privacy"></a>

<br><br>

![Flutter](https://img.shields.io/badge/Flutter-3.x-02569B?style=flat-square&logo=flutter&logoColor=white)
![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?style=flat-square&logo=dart&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Android_8.0%2B_(API_26)-3DDC84?style=flat-square&logo=android&logoColor=white)
![UI](https://img.shields.io/badge/UI-Hebrew_RTL-4B5563?style=flat-square)
![Network](https://img.shields.io/badge/Network-Offline_Only-16A34A?style=flat-square)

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
- [🎮 Interactive Workflow](#-interactive-workflow)

</td>
<td valign="top" width="33%">

**Operations**
- [🛡️ Permissions & Privacy](#️-permissions--privacy)
- [🧱 Project Structure](#-project-structure)
- [🔧 Configuration Matrix](#-configuration-matrix)

</td>
<td valign="top" width="33%">

**Reference**
- [💡 Design Decisions / Reliability](#-design-decisions--reliability)
- [⚠️ Known Limitations](#️-known-limitations)
- [📜 Terms & Credits](#-terms--credits)

</td>
</tr>
</table>

---

## ✨ Features

<table>
<tr>
<td width="33%" valign="top">

### 🌙 Screen-Event Sleep Detection
Infers overnight windows via `UsageStatsManager.queryEvents` (`SCREEN_NON_INTERACTIVE` / `SCREEN_INTERACTIVE`).
Ignores app names and screen content, treating screen-on stretches under 20 minutes as awakenings.

</td>
<td width="33%" valign="top">

### 🎯 Adaptive Bedtime & Window Bounds
Learns a rolling 14-day bedtime floor once 3+ nights exist (60-minute lead, 21:00 fallback).
Supports an optional fixed sleep window (`SleepWindowPreference`) to clip detection bounds.

</td>
<td width="33%" valign="top">

### 🏃 Motion Sensor Corroboration
Opt-in integration with Google Play Services Activity Recognition Sleep API (`SleepSensorReceiver`).
Rejects candidate nights below 50% stillness and flags overlap/confidence checks on recorded nights.

</td>
</tr>
<tr>
<td width="33%" valign="top">

### ✏️ Timeline Editing & Awake Breaks
Drag start and end handles in `NightScreen` to correct a night, marking it `corrected` against future overwrites.
Three similar edits (within 15 minutes) fold into persistent prediction offsets; supports manual awake breaks.

</td>
<td width="33%" valign="top">

### ⏱️ Independent Nap Timers
Runs power-nap countdowns with `AlarmManager.setAlarmClock` and a full-screen `NapAlarmActivity` over lock screens.
Includes a 20-second audio ramp, vibration, +5 minute snooze, and customizable 5-180 minute presets.

</td>
<td width="33%" valign="top">

### ⏰ Smart Wake & Reminders
Arms an Android Clock alarm (or system fallback) for sleep start + target duration, capped at a latest wake hour.
Schedules evening bedtime, still-awake, morning summary, and missing-night local notifications.

</td>
</tr>
<tr>
<td width="33%" valign="top">

### 📊 Trends, Charts & Hygiene Cards
Visualizes 7-day and 30-day duration, bedtime/wake trends, and nap bars in `ChartsScreen`.
Surfaces one pattern-matched, peer-reviewed sleep hygiene tip card on the Today dashboard.

</td>
<td width="33%" valign="top">

### 🏥 Health Connect Backfill
Opt-in export writes `SleepSessionRecord` entries to Android Health Connect (`WRITE_SLEEP`).
Includes 6-hour WorkManager background capture (`NightCaptureWorker`) when battery is not low.

</td>
<td width="33%" valign="top">

### 📤 Local SQLite & CSV / Log Export
Stores nights, segments, awake breaks, naps, and sensor events in local `sheket.db` (SQLite schema v6).
Exports nights and naps to CSV or diagnostic traces (`sheket_trace.log`) via Android share sheet.

</td>
</tr>
</table>

---

## 🧠 Architecture

Sheket pairs a Flutter UI (stateful widgets, `sqflite`, `shared_preferences`, `flutter_local_notifications`) with native Android Kotlin services over `MethodChannel` bridges. Both Dart (`SqfliteNightRepository`, `PlatformSensorSource`) and Kotlin (`SensorEventsDatabase`) share the same on-device `sheket.db` SQLite database, while `UsageEventsReader` and `NightCaptureWorker` feed screen-event telemetry without keeping a foreground service running.

```
Android UsageStatsManager ──(sheket/usage)──> PlatformUsageSource
                                                     │
Google Play Sleep API ──> SleepSensorReceiver ──> sheket.db (sensor_events)
                                                     │
                                                     ▼
SharedPreferences (offsets, preferred window) ──> NightRepository.syncFromUsageSource()
                                                     │
                                      findSleepWindow() + sensorMotionInWindow()
                                                     │
                                                     ▼
                                     sheket.db (nights, segments, night_breaks)
                                        │                     │
                                        ▼                     ▼
                          TodayScreen / ChartsScreen     HealthWriter (opt-in)
```

---

## 🚀 Quick Start

Prerequisites: Android SDK (minSdk 26 / Android 8.0+), Flutter `3.x` with Dart `^3.13.0`, and an Android device or emulator.

```bash
# Clone and install Dart/Flutter dependencies
git clone https://github.com/Omer-Dahan/sleep-tracker.git
cd sleep-tracker
flutter pub get

# Run the unit and widget test suite
flutter test

# Run on a connected Android device (live UsageStatsManager mode)
flutter run

# Optional: run with in-memory 21-night demo data (no usage permission needed)
flutter run --dart-define=SEED_DEMO=true

# Build a release APK (uses debug signing config by default until configured)
flutter build apk --release
```

---

## 🎮 Interactive Workflow

On first launch, two gates guard the shell (`lib/app.dart`): `UsagePermissionGate` prompts for Android Usage Access (`PACKAGE_USAGE_STATS`), and `ReminderPermissionGate` requests notification and exact-alarm permissions. Once cleared, `_NavShell` loads the four Hebrew RTL tabs:

1. **Today (`היום`)** - Shows last night's sleep duration, bedtime, wake time, awakenings, sensor corroboration badge, a 7-day timeline bar chart, a manual **Scan now** button, and one pattern-matched sleep hygiene card. Tapping any night opens `NightScreen` to drag sleep boundaries or log awake breaks.
2. **Charts (`גרפים`)** - Switches between 7-day and 30-day views of sleep duration, bedtime/wake consistency, and recorded naps (requires at least 2 recorded nights).
3. **Naps (`תנומות`)** - Pick or customize quick-start nap presets (defaults: 20, 30, 45, 90 min), start a countdown, add +5 minutes, or dismiss/snooze the full-screen `NapAlarmActivity`.
4. **Settings (`הגדרות`)** - Manage Usage Access, Health Connect sync and status diagnostics, fixed sleep window bounds, smart wake alarm, reminder toggles and decision logs, motion sensor corroboration, nap defaults and 60-second alarm test, appearance (light/dark/scheduled 07:00-21:00, accent palette, headline font, text scale), CSV export, and diagnostic log export.

---

## 🛡️ Permissions & Privacy

Sheket is designed as an **offline-only** tracker. `android/app/src/main/AndroidManifest.xml` explicitly removes network permissions via `tools:node="remove"` (`INTERNET` and `ACCESS_NETWORK_STATE`) and disables cloud backup (`android:allowBackup="false"`, `android:fullBackupContent="false"`).

| Permission | Scope | Purpose in Code |
|---|---|---|
| `PACKAGE_USAGE_STATS` | Required | Queries screen lock/unlock timestamps via `UsageStatsManager` (`UsageEventsReader.kt`); never inspects app usage or screen content. |
| `POST_NOTIFICATIONS` | Optional (Android 13+) | Delivers bedtime reminders, morning summaries, and alarm notifications (`ReminderPlanner`). |
| `SCHEDULE_EXACT_ALARM` / `USE_EXACT_ALARM` | Optional | Fires exact-time nap alarms, wake alarms, and reminder checks (`NapAlarm.kt`, `ReminderAlarms.kt`). |
| `USE_FULL_SCREEN_INTENT` | Optional (Android 14+) | Displays `NapAlarmActivity` / `WakeAlarmActivity` above the lock screen when an alarm rings. |
| `SET_ALARM` | Optional | Delegates smart wake alarms to the device's system Clock app (`ClockAlarm.kt`). |
| `RECEIVE_BOOT_COMPLETED` | Automatic | Re-registers `SleepCaptureScheduler` WorkManager jobs and `ReminderAlarms` after device reboot (`BootCompletedReceiver.kt`). |
| `ACTIVITY_RECOGNITION` | Opt-in | Subscribes to Google Play Services Sleep API (`SleepSegmentRequest`) for motion corroboration (`MainActivity.kt`). |
| `health.WRITE_SLEEP` | Opt-in | Writes `SleepSessionRecord` entries to Health Connect on user toggle or periodic background capture. |

Data leaves the device only when you explicitly share an exported CSV/diagnostic log through Android's share sheet (`share_plus`) or opt in to writing sleep sessions to Health Connect.

---

## 🧱 Project Structure

```
sleep-tracker/
├── pubspec.yaml                  # Package manifest (sheket 1.3.10+32, Dart ^3.13.0)
├── analysis_options.yaml         # Flutter lint rules
├── lib/
│   ├── main.dart                 # App entry point and background reminder isolate entry
│   ├── app.dart                  # Theme, Hebrew RTL shell, permission gates, 4-tab navigation
│   ├── core/
│   │   ├── sleep_algorithm.dart  # Screen-off windowing, 20m awakening split, 3h min, 20:00-04:00 bracket
│   │   ├── models.dart           # ScreenEvent & ScreenEventType wire mapping
│   │   ├── usage_source.dart     # MethodChannel bridge (sheket/usage) + FakeUsageSource
│   │   ├── sensor_source.dart    # MethodChannel bridge (sheket/sensors) + corroborateNight()
│   │   ├── sensor_motion.dart    # Stillness fraction & motion stretch calculation
│   │   ├── learned_bedtime.dart  # 14-day noon-to-noon rolling bedtime average (min 3 nights)
│   │   ├── sleep_window_preference.dart # Optional user-defined sleep window bounds
│   │   ├── clock_alarm.dart      # Smart wake alarm logic (com.omer.sheket/alarm)
│   │   ├── reminder_planner.dart # Evening, still-awake, morning, and missing-night scheduler
│   │   ├── nap.dart              # Nap data model (running, completed, cancelled)
│   │   ├── nap_presets.dart      # Validated nap preset persistence (5-180 min, step 5)
│   │   ├── health_writer.dart    # Opt-in Health Connect WRITE_SLEEP bridge (sheket/health)
│   │   ├── health_cards.dart     # 10 evidence-cited sleep hygiene cards & triggers
│   │   ├── error_log.dart        # 500-line local ring buffer (sheket_trace.log)
│   │   └── appearance_preferences.dart # Theme mode, accent, font, text scale prefs
│   ├── data/
│   │   ├── night_repository.dart # SQLite schema v6 (nights, segments, night_breaks, naps), pruning
│   │   ├── night_csv.dart        # Separate night and nap CSV encoders
│   │   └── demo_seed.dart        # 21-night in-memory seed (--dart-define=SEED_DEMO=true)
│   └── ui/
│       ├── screens/              # Today, Charts, Naps, Night editor, Settings, Permissions
│       ├── widgets/              # HealthCardsSection, TimeWheelSheet, PressScale
│       ├── theme/                # Material 3 light/dark tokens, FrankRuhlLibre & Heebo fonts
│       └── strings.dart          # Hebrew UI copy
├── android/app/src/main/
│   ├── AndroidManifest.xml       # Permissions, receivers, INTERNET/backup removal
│   └── kotlin/com/omer/sheket/   # MainActivity, UsageEventsReader, SleepAlgorithm,
│                                 # NightCaptureWorker, SleepSensorReceiver, SensorEventsDatabase,
│                                 # ClockAlarm, NapAlarm, ReminderAlarms, NativeCrashHandler
└── test/                         # Unit, repository, widget, and golden image tests
```

---

## 🔧 Configuration Matrix

All runtime settings are persisted locally in `SharedPreferences` (plus compile-time `--dart-define=SEED_DEMO=true` for demo mode).

| Key / Flag | Group | What it does | Effective Default |
|---|---|---|---|
| `SEED_DEMO` (`--dart-define`) | Build | Uses in-memory repositories seeded with 21 synthetic nights instead of SQLite and `UsageStatsManager`. | `false` |
| `sleep_window_minutes` | Detection | Optional `[startMinute, endMinute]` bounds on a noon-to-noon axis overriding learned bedtime. | Unset (auto) |
| `offset_start_minutes` / `offset_end_minutes` | Detection | Learned correction offsets applied to newly detected windows after 3 matching manual edits. | `0` |
| `sensor_corroboration_enabled` | Sensors | Enables Google Play Services Sleep API checks during sync and 7-day backfill. | `false` |
| `health_write_enabled` | Health Connect | Enables writing `SleepSessionRecord` entries to Health Connect on sync/backfill. | `false` |
| `clock_alarm_enabled` | Wake Alarm | Enables automatic smart wake alarm arming during evening hours (20:00-02:00) or manual toggle. | `true` |
| `clock_alarm_sleep_minutes` | Wake Alarm | Target sleep duration in minutes (`420` to `600` in 30-min steps). | `480` (8h) |
| `clock_alarm_latest_minute` | Wake Alarm | Latest wake cap in minutes from midnight (`0`-`1439`). | `540` (09:00) |
| `reminder_evening_enabled` / `reminder_morning_enabled` | Reminders | Toggles bedtime lead-time (30 min) and morning summary (20 min post-wake) alerts. | `true` |
| `reminder_still_awake_enabled` / `reminder_missing_night_enabled` | Reminders | Toggles follow-up still-awake and morning missing-night notifications. | `true` |
| `nap_last_minutes` / `nap_presets` | Naps | Last selected nap duration (`5`-`180` min) and JSON preset list. | `20` / 4 presets |
| `nap_escalating_sound` | Naps | Controls escalating volume preference in Settings for nap alarms. | `true` |
| `appearance_mode` | Appearance | Theme mode: `light`, `dark`, or `scheduled` (light 07:00-21:00, dark otherwise). | `light` |
| `appearance_accent` / `appearance_headline` / `appearance_text_size` | Appearance | Accent color (`terracotta`, `pine`, `charcoal`), headline font (`frankRuhlLibre`, `heebo`), text scale (`0.9`, `1.0`, `1.15`). | `terracotta` / `frankRuhlLibre` / `1.0` |

---

## 💡 Design Decisions / Reliability

- **Single shared SQLite file (`sheket.db`)** - Both Dart (`sqflite`) and Kotlin (`SensorEventsDatabase.kt`) read and write the same SQLite database without colliding on `user_version` migrations, avoiding cross-process IPC serialization for sensor bursts.
- **Immutable user corrections** - Manually adjusted nights set `corrected = true`, and `NightRepository.upsertNight(..., overwriteCorrected: false)` refuses to clobber them during background or foreground rescans.
- **No-internet manifest enforcement** - Rather than relying on code discipline alone, `AndroidManifest.xml` declares `tools:node="remove"` on `INTERNET` and `ACCESS_NETWORK_STATE`, preventing third-party dependencies from silently introducing network access.
- **Bounded local diagnostics and sensor retention** - `NightRepository.pruneLocalData()` runs at most once per day to purge `sensor_events` older than 30 days and orphan segments, while `ErrorLog` caps `sheket_trace.log` at 500 lines.
- **Dual-language detector mirror** - `SleepAlgorithm.kt` mirrors `sleep_algorithm.dart`'s 3-hour minimum, 20-minute awakening split, and 20:00-04:00 start bracket so background WorkManager runs can detect nights without spinning up a Flutter isolate.

---

## ⚠️ Known Limitations

- **Android only (no iOS target)** - No `ios/` runner exists in the repository; `UsageStatsManager`, Health Connect, and Google Play Services Sleep API are Android-specific.
- **Hebrew RTL interface only** - All UI strings (`lib/ui/strings.dart`) and reminder copy (`ReminderCopy`) are hardcoded in Hebrew with `Locale('he')` and `TextDirection.rtl`.
- **Phone-usage proxy** - Sleep detection infers stillness from screen lock/unlock events (and optional phone Sleep API sensors); leaving the phone playing media, charging elsewhere, or being used by someone else will skew detection unless manually corrected.
- **Release signing configuration** - `android/app/build.gradle.kts` currently points `buildTypes.release` to the debug signing config (`signingConfigs.getByName("debug")`) and keeps `android/key.properties` gitignored for local setup.
- **No open-source grant file in repository** - `pubspec.yaml` specifies `publish_to: 'none'` and no repository terms file is currently committed.

---

## 📜 Terms & Credits

All rights are reserved by the repository owner until an explicit open-source grant file is added (`pubspec.yaml` sets `publish_to: 'none'`). Built with Flutter, Dart, Android Health Connect, and Google Play Services Activity Recognition.
