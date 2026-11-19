package com.omer.sheket

import android.app.Activity
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.provider.AlarmClock
import android.provider.Settings
import android.view.Gravity
import android.widget.Button
import androidx.lifecycle.Lifecycle
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Calendar

internal class ClockAlarm(private val activity: MainActivity) {
    private val alarms = activity.getSystemService(AlarmManager::class.java)
    private val notifications = activity.getSystemService(NotificationManager::class.java)
    private val prefs = activity.getSharedPreferences("wake_alarm", Context.MODE_PRIVATE)

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val hour = call.argument<Int>("hour")
        val minute = call.argument<Int>("minute")
        when (call.method) {
            "clockAlarmState" -> result.success(state())
            "armClockAlarm", "cancelClockAlarm" -> {
                if (hour == null || hour !in 0..23 || minute == null || minute !in 0..59) {
                    result.error("invalid_time", "Invalid alarm time", null)
                    return
                }
                val response = when {
                    !activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) ->
                        state("foreground_required")
                    call.method == "armClockAlarm" ->
                        arm(hour, minute, call.argument<String>("label") ?: "שקט",
                            call.argument<Number>("time")?.toLong())
                    else -> cancel(hour, minute)
                }
                result.success(response)
            }
            else -> result.notImplemented()
        }
    }

    private fun bootCount() =
        Settings.Global.getInt(activity.contentResolver, Settings.Global.BOOT_COUNT, -1)

    private fun state(reason: String? = null): Map<String, Any?> {
        val time = prefs.getLong("time", 0)
        val mechanism = prefs.getString("mechanism", null)
        val active = time > System.currentTimeMillis() && when (mechanism) {
            "clock" -> true
            "system" -> prefs.getInt("boot", -2) == bootCount() &&
                wakeDelivery(activity, PendingIntent.FLAG_NO_CREATE) != null &&
                (Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms())
            else -> false
        }
        val confirmed = active && (mechanism == "system" ||
            alarms.nextAlarmClock?.let {
                it.triggerTime == time && it.showIntent?.creatorPackage ==
                    prefs.getString("clock_package", null)
            } == true)
        return mapOf(
            "armed" to confirmed,
            "mechanism" to mechanism.takeIf { active },
            "time" to time.takeIf { active },
            "reason" to (reason ?: when {
                active && mechanism == "clock" && !confirmed -> "clock_requested"
                !active && time != 0L -> "no_pending_alarm"
                else -> null
            }),
        )
    }

    private fun arm(hour: Int, minute: Int, label: String, requested: Long?): Map<String, Any?> {
        val now = System.currentTimeMillis()
        val next = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            if (timeInMillis <= now) add(Calendar.DATE, 1)
        }.timeInMillis
        if (requested != null && requested != next) return state(
            if (requested <= now) "past" else "unavailable"
        )
        val current = state()
        if (current["time"] == next) return current

        val intent = clockIntent(AlarmClock.ACTION_SET_ALARM, hour, minute)
            .putExtra(AlarmClock.EXTRA_MESSAGE, label)
            .putExtra(AlarmClock.EXTRA_SKIP_UI, true)
        val handler = intent.resolveActivity(activity.packageManager)
        if (handler != null) {
            intent.component = handler
            if (launch(intent)) {
                save(next, "clock", handler.packageName)
                return state()
            }
        }

        if (Build.VERSION.SDK_INT >= 31 && !alarms.canScheduleExactAlarms()) {
            return state("exact_alarm_denied")
        }
        createWakeChannel(notifications)
        if (!notifications.areNotificationsEnabled() ||
            notifications.getNotificationChannel(WAKE_CHANNEL).importance == NotificationManager.IMPORTANCE_NONE) {
            return state("notifications_disabled")
        }
        val delivery = checkNotNull(wakeDelivery(activity, PendingIntent.FLAG_UPDATE_CURRENT, label))
        try {
            alarms.setAlarmClock(AlarmManager.AlarmClockInfo(next, wakeScreen(activity)), delivery)
        } catch (_: SecurityException) {
            delivery.cancel()
            return state("exact_alarm_denied")
        }
        save(next, "system", null)
        return state()
    }

    private fun save(time: Long, mechanism: String, clockPackage: String?) {
        prefs.edit().putLong("time", time).putString("mechanism", mechanism)
            .putString("clock_package", clockPackage).putInt("boot", bootCount()).apply()
    }

    private fun cancel(hour: Int, minute: Int): Map<String, Any?> {
        val current = state()
        val time = current["time"] as? Long ?: return current
        val scheduled = Calendar.getInstance().apply { timeInMillis = time }
        if (scheduled.get(Calendar.HOUR_OF_DAY) != hour ||
            scheduled.get(Calendar.MINUTE) != minute) return state("unavailable")
        when (current["mechanism"]) {
            "clock" -> {
                val intent = clockIntent(AlarmClock.ACTION_DISMISS_ALARM, hour, minute)
                    .setPackage(prefs.getString("clock_package", null))
                    .putExtra(AlarmClock.EXTRA_ALARM_SEARCH_MODE, AlarmClock.ALARM_SEARCH_MODE_TIME)
                if (!launch(intent)) return state("unavailable")
            }
            "system" -> {
                wakeDelivery(activity, PendingIntent.FLAG_NO_CREATE)?.let {
                    alarms.cancel(it)
                    it.cancel()
                }
                notifications.cancel(WAKE_ID)
            }
        }
        prefs.edit().clear().apply()
        return state()
    }

    private fun clockIntent(action: String, hour: Int, minute: Int) =
        Intent(action).putExtra(AlarmClock.EXTRA_HOUR, hour).putExtra(AlarmClock.EXTRA_MINUTES, minute)

    private fun launch(intent: Intent): Boolean = try {
        activity.startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }
}

private const val WAKE_CHANNEL = "wake_alarm"
private const val WAKE_ID = 1008

private fun wakeDelivery(context: Context, flags: Int, label: String? = null): PendingIntent? =
    PendingIntent.getBroadcast(
        context, WAKE_ID, Intent(context, WakeAlarmReceiver::class.java).putExtra("label", label),
        flags or PendingIntent.FLAG_IMMUTABLE,
    )

private fun wakeScreen(context: Context): PendingIntent =
    PendingIntent.getActivity(
        context, WAKE_ID, Intent(context, WakeAlarmActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

private fun createWakeChannel(notifications: NotificationManager) {
    val channel = NotificationChannel(WAKE_CHANNEL, "שעון מעורר", NotificationManager.IMPORTANCE_HIGH)
    channel.setSound(
        RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
        AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build(),
    )
    notifications.createNotificationChannel(channel)
}

class WakeAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        wakeDelivery(context, PendingIntent.FLAG_NO_CREATE)?.cancel()
        val notifications = context.getSystemService(NotificationManager::class.java)
        createWakeChannel(notifications)
        val screen = wakeScreen(context)
        notifications.notify(
            WAKE_ID,
            Notification.Builder(context, WAKE_CHANNEL)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle("שעון מעורר")
                .setContentText(intent.getStringExtra("label") ?: "שקט")
                .setCategory(Notification.CATEGORY_ALARM)
                .setContentIntent(screen)
                .setFullScreenIntent(screen, true)
                .setAutoCancel(true)
                .build(),
        )
    }
}

class WakeAlarmActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
        setContentView(Button(this).apply {
            text = "כבה שעון מעורר"
            gravity = Gravity.CENTER
            setOnClickListener {
                getSystemService(NotificationManager::class.java).cancel(WAKE_ID)
                finishAndRemoveTask()
            }
        })
    }
}
