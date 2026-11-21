package com.omer.sheket

import android.app.Activity
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.net.Uri
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

private const val TAG = "NapAlarm"

/** Spike: proves AlarmManager.setAlarmClock + full-screen intent wakes the screen for a nap timer. */
internal class NapAlarm(private val activity: MainActivity) {
    private val alarms = activity.getSystemService(AlarmManager::class.java)
    private val notifications = activity.getSystemService(NotificationManager::class.java)
    private val prefs = activity.getSharedPreferences("nap_alarm", Context.MODE_PRIVATE)

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "napTimerState" -> result.success(state())
            "armNapTimer" -> {
                val minutes = call.argument<Int>("minutes")
                if (minutes == null || minutes <= 0) {
                    Log.w(TAG, "armNapTimer: invalid_minutes argument=$minutes")
                    result.error("invalid_minutes", "minutes must be a positive integer", null)
                    return
                }
                result.success(arm(minutes * 60_000L, call.argument<String>("label") ?: "תנומה"))
            }
            // Diagnostic entry point: fires the alarm in 60s regardless of any minutes argument.
            "showNapAlarmNow" -> result.success(arm(60_000L, call.argument<String>("label") ?: "אבחון"))
            "cancelNapTimer" -> result.success(cancel())
            "openFullScreenIntentSettings" -> {
                openFullScreenIntentSettings()
                result.success(null)
            }
            "openExactAlarmSettings" -> {
                openSettings(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, appUri()))
                result.success(null)
            }
            "openNotificationSettings" -> {
                openSettings(
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                    } else {
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, appUri())
                    },
                )
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun fullScreenAllowed(): Boolean = Build.VERSION.SDK_INT < 34 || notifications.canUseFullScreenIntent()

    private fun state(reason: String? = null): Map<String, Any?> {
        val time = prefs.getLong("time", 0)
        val fullScreenAllowed = fullScreenAllowed()
        val active = time > System.currentTimeMillis() &&
            napDelivery(activity, PendingIntent.FLAG_NO_CREATE) != null &&
            (Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms())
        val confirmed = active && alarms.nextAlarmClock?.triggerTime == time
        val limited = confirmed && !fullScreenAllowed
        val resolvedReason = reason ?: when {
            active && !confirmed -> "unconfirmed"
            !active && time != 0L -> "no_pending_alarm"
            else -> null
        }
        Log.i(
            TAG,
            "state: armed=$confirmed limited=$limited time=$time reason=$resolvedReason fullScreenAllowed=$fullScreenAllowed",
        )
        return mapOf(
            "armed" to confirmed,
            "limited" to limited,
            "time" to time.takeIf { active },
            "reason" to resolvedReason,
            "fullScreenAllowed" to fullScreenAllowed,
            "ringUtc" to time.takeIf { it != 0L },
            "dismissed" to prefs.getBoolean("dismissed", false),
            "endedUtc" to prefs.getLong("endedUtc", 0).takeIf { it != 0L },
            "snoozed" to prefs.getBoolean("snoozed", false),
            "cancelled" to prefs.getBoolean("cancelled", false),
        )
    }

    private fun arm(delayMs: Long, label: String): Map<String, Any?> {
        if (Build.VERSION.SDK_INT >= 31 && !alarms.canScheduleExactAlarms()) {
            Log.w(TAG, "arm: denied, exact alarms not permitted")
            return state("exact_alarm_denied")
        }
        createNapChannel(notifications)
        if (!notifications.areNotificationsEnabled() ||
            notifications.getNotificationChannel(NAP_CHANNEL).importance == NotificationManager.IMPORTANCE_NONE
        ) {
            Log.w(TAG, "arm: denied, notifications disabled")
            return state("notifications_disabled")
        }
        val next = System.currentTimeMillis() + delayMs
        val minutes = (delayMs / 60_000L).toInt()
        val delivery = checkNotNull(napDelivery(activity, PendingIntent.FLAG_UPDATE_CURRENT, label, minutes))
        try {
            alarms.setAlarmClock(AlarmManager.AlarmClockInfo(next, napScreen(activity, minutes)), delivery)
        } catch (_: SecurityException) {
            Log.e(TAG, "arm: SecurityException scheduling alarm clock")
            delivery.cancel()
            return state("exact_alarm_denied")
        }
        prefs.edit().clear().putLong("time", next).apply()
        Log.i(TAG, "arm: scheduled for $next ($label) fullScreenAllowed=${fullScreenAllowed()}")
        return state()
    }

    private fun cancel(): Map<String, Any?> {
        napDelivery(activity, PendingIntent.FLAG_NO_CREATE)?.let {
            alarms.cancel(it)
            it.cancel()
        }
        notifications.cancel(NAP_ID)
        prefs.edit().clear().putBoolean("cancelled", true).apply()
        Log.i(TAG, "cancel: nap timer cancelled")
        return state()
    }

    private fun openFullScreenIntentSettings() {
        openSettings(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT).setData(appUri()))
    }

    private fun appUri(): Uri = Uri.parse("package:${activity.packageName}")

    private fun openSettings(intent: Intent) {
        Log.i(TAG, "openSettings: launching ${intent.action}")
        activity.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}

private const val NAP_CHANNEL = "nap_alarm"
private const val NAP_ID = 1009

private fun napDelivery(context: Context, flags: Int, label: String? = null, minutes: Int = 0): PendingIntent? =
    PendingIntent.getBroadcast(
        context, NAP_ID,
        Intent(context, NapAlarmReceiver::class.java).putExtra("label", label).putExtra("minutes", minutes),
        flags or PendingIntent.FLAG_IMMUTABLE,
    )

private fun napScreen(context: Context, minutes: Int = 0): PendingIntent =
    PendingIntent.getActivity(
        context, NAP_ID, Intent(context, NapAlarmActivity::class.java)
            .putExtra("minutes", minutes)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

private fun createNapChannel(notifications: NotificationManager) {
    val channel = NotificationChannel(NAP_CHANNEL, "התראת תנומה", NotificationManager.IMPORTANCE_HIGH)
    channel.setSound(
        RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
        AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build(),
    )
    notifications.createNotificationChannel(channel)
}

class NapAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val notifications = context.getSystemService(NotificationManager::class.java)
        createNapChannel(notifications)
        val screen = napScreen(context, intent.getIntExtra("minutes", 0))
        notifications.notify(
            NAP_ID,
            Notification.Builder(context, NAP_CHANNEL)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle("התראת תנומה")
                .setContentText(intent.getStringExtra("label") ?: "תנומה")
                .setCategory(Notification.CATEGORY_ALARM)
                .setContentIntent(screen)
                .setFullScreenIntent(screen, true)
                .setAutoCancel(true)
                .build(),
        )
        Log.i(TAG, "onReceive: nap notification posted with full-screen intent")
    }
}

class NapAlarmActivity : Activity() {
    private var player: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private val handler = Handler(Looper.getMainLooper())
    private var rampStart = 0L
    private val prefs by lazy { getSharedPreferences("nap_alarm", Context.MODE_PRIVATE) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setContentView(buildRingingView(intent.getIntExtra("minutes", 0)))
        Log.i(TAG, "onCreate: ringing activity shown, SDK=${Build.VERSION.SDK_INT}")
        startAlarm()
    }

    private fun buildRingingView(minutes: Int): View {
        val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
            Configuration.UI_MODE_NIGHT_YES
        val background = if (dark) Color.parseColor("#14100D") else Color.parseColor("#F6F1EA")
        val ink = if (dark) Color.parseColor("#F2ECE3") else Color.parseColor("#2B2622")
        val pine = Color.parseColor("#3F6659")
        val clay = Color.parseColor("#B5624A")
        val now = SimpleDateFormat("HH:mm", Locale.US).format(Date())

        val root = LinearLayout(this).apply {
            layoutDirection = View.LAYOUT_DIRECTION_RTL
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(background)
            setPadding(dp(32), dp(32), dp(32), dp(32))
        }

        val clock = TextView(this).apply {
            text = now
            textSize = 64f
            typeface = Typeface.SERIF
            setTextColor(ink)
            gravity = Gravity.CENTER
        }
        val title = TextView(this).apply {
            text = "קום, התנומה נגמרה"
            textSize = 28f
            typeface = Typeface.SERIF
            setTextColor(ink)
            gravity = Gravity.CENTER
            setPadding(0, dp(16), 0, 0)
        }
        val durationText = if (minutes == 1) "תנומה של דקה" else "תנומה של $minutes דקות"
        val subtitle = TextView(this).apply {
            text = "$durationText · $now"
            textSize = 14f
            alpha = 0.7f
            setTextColor(ink)
            gravity = Gravity.CENTER
            setPadding(0, dp(8), 0, dp(40))
        }
        val wakeButton = Button(this).apply {
            text = "אני ער"
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            setBackground(
                GradientDrawable().apply {
                    setColor(pine)
                    cornerRadius = dp(14).toFloat()
                },
            )
            setOnClickListener { dismiss() }
        }
        val snoozeButton = Button(this).apply {
            text = "עוד 5 דקות"
            gravity = Gravity.CENTER
            setTextColor(clay)
            setBackground(
                GradientDrawable().apply {
                    setStroke(dp(2), clay)
                    cornerRadius = dp(14).toFloat()
                    setColor(Color.TRANSPARENT)
                },
            )
            setOnClickListener { snooze() }
        }

        root.addView(clock)
        root.addView(title)
        root.addView(subtitle)
        root.addView(wakeButton, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(56)))
        root.addView(
            snoozeButton,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(56)).apply {
                topMargin = dp(12)
            },
        )
        return root
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    private fun startAlarm() {
        player = MediaPlayer().apply {
            setAudioAttributes(
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build(),
            )
            setDataSource(
                this@NapAlarmActivity,
                RingtoneManager.getActualDefaultRingtoneUri(this@NapAlarmActivity, RingtoneManager.TYPE_ALARM)
                    ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
            )
            isLooping = true
            setVolume(0.3f, 0.3f)
            prepare()
            start()
        }
        rampStart = System.currentTimeMillis()
        rampVolume()
        vibrator = getSystemService(Vibrator::class.java)
        vibrator?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 500, 500), 0))
        Log.i(TAG, "startAlarm: looping alarm stream started with 20s ramp and repeating vibration")
    }

    private fun rampVolume() {
        val player = player ?: return
        val fraction = ((System.currentTimeMillis() - rampStart).toFloat() / 20_000f).coerceIn(0f, 1f)
        val level = 0.3f + 0.7f * fraction
        player.setVolume(level, level)
        if (fraction < 1f) handler.postDelayed(::rampVolume, 200)
    }

    private fun dismiss() {
        prefs.edit()
            .putLong("endedUtc", System.currentTimeMillis())
            .putBoolean("dismissed", true)
            .remove("snoozed")
            .apply()
        Log.i(TAG, "dismiss: user acknowledged the end of the nap")
        stopAndFinish()
    }

    private fun snooze() {
        val next = System.currentTimeMillis() + 5 * 60_000L
        val alarms = getSystemService(AlarmManager::class.java)
        val delivery = napDelivery(this, PendingIntent.FLAG_UPDATE_CURRENT, intent.getStringExtra("label"), 5)
        if (delivery != null) {
            try {
                alarms.setAlarmClock(AlarmManager.AlarmClockInfo(next, napScreen(this, 5)), delivery)
            } catch (_: SecurityException) {
                Log.e(TAG, "snooze: SecurityException scheduling alarm clock")
            }
        }
        prefs.edit()
            .putLong("time", next)
            .putBoolean("snoozed", true)
            .remove("dismissed")
            .remove("endedUtc")
            .apply()
        Log.i(TAG, "snooze: rearmed for $next")
        stopAndFinish()
    }

    private fun stopAndFinish() {
        Log.i(TAG, "stopAndFinish: user dismissed the alarm")
        handler.removeCallbacksAndMessages(null)
        vibrator?.cancel()
        vibrator = null
        player?.stop()
        player?.release()
        player = null
        getSystemService(NotificationManager::class.java).cancel(NAP_ID)
        finishAndRemoveTask()
    }

    override fun onDestroy() {
        super.onDestroy()
        Log.i(TAG, "onDestroy: releasing player and vibration")
        handler.removeCallbacksAndMessages(null)
        vibrator?.cancel()
        vibrator = null
        player?.release()
        player = null
    }
}
