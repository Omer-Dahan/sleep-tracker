package com.omer.sheket

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/** Exact wakeups for reminders that need fresh sleep evidence before posting. */
object ReminderAlarms {
    private const val channelName = "sheket/reminder_alarms"
    private const val prefsName = "sheket_reminder_alarms"

    private fun prefs(context: Context) = context.getSharedPreferences(prefsName, Context.MODE_PRIVATE)

    private fun pending(context: Context, id: Int, time: Long, flags: Int): PendingIntent? =
        PendingIntent.getBroadcast(
            context, id,
            Intent(context, ReminderAlarmReceiver::class.java)
                .putExtra("id", id).putExtra("time", time),
            flags or PendingIntent.FLAG_IMMUTABLE,
        )

    fun install(context: Context, engine: FlutterEngine, delivery: Map<String, Number>? = null, done: () -> Unit = {}) {
        MethodChannel(engine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            val id = call.argument<Int>("id")
            val alarm = context.getSystemService(AlarmManager::class.java)
            val store = prefs(context)
            try {
                when (call.method) {
                    "schedule" -> {
                        val alarmId = requireNotNull(id)
                        val time = requireNotNull(call.argument<Number>("time")).toLong()
                        val key = alarmId.toString()
                        if (store.getLong(key, 0) == time &&
                            pending(context, alarmId, time, PendingIntent.FLAG_NO_CREATE) != null
                        ) {
                            result.success(null)
                        } else {
                            val operation = requireNotNull(pending(context, alarmId, time, PendingIntent.FLAG_UPDATE_CURRENT))
                            alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, time, operation)
                            store.edit().putLong(key, time).apply()
                            result.success(store.all.size)
                        }
                    }
                    "cancel" -> {
                        val alarmId = requireNotNull(id)
                        pending(context, alarmId, 0, PendingIntent.FLAG_NO_CREATE)?.let {
                            alarm.cancel(it)
                            it.cancel()
                        }
                        store.edit().remove(alarmId.toString()).apply()
                        result.success(null)
                    }
                    "time" -> result.success(store.getLong(id.toString(), 0).takeIf { it != 0L })
                    "isInteractive" -> result.success(context.getSystemService(PowerManager::class.java).isInteractive)
                    "delivery" -> result.success(delivery)
                    "done" -> {
                        result.success(null)
                        done()
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                NativeErrorLog.record(context, "ReminderAlarms", error)
                result.error("reminder_alarm_failed", error.message, null)
            }
        }
    }

    fun consume(context: Context, id: Int, time: Long): Boolean {
        val store = prefs(context)
        if (time == 0L || store.getLong(id.toString(), 0) != time) return false
        store.edit().remove(id.toString()).apply()
        return true
    }

    fun restore(context: Context) {
        prefs(context).edit().clear().apply()
    }
}

class ReminderAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra("id", 0)
        val time = intent.getLongExtra("time", 0)
        if (!ReminderAlarms.consume(context, id, time)) return
        runPlanner(context, id, time, goAsync())
    }

    companion object {
        fun runPlanner(context: Context, id: Int, time: Long, broadcast: PendingResult) {
            val app = context.applicationContext
            val handler = Handler(Looper.getMainLooper())
            var engine: FlutterEngine? = null
            var finished = false
            val finish = Runnable {
                if (!finished) {
                    finished = true
                    engine?.destroy()
                    broadcast.finish()
                }
            }
            handler.postDelayed(finish, 8500)
            try {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(app)
                loader.ensureInitializationCompleteAsync(app, null, handler) {
                    if (finished) return@ensureInitializationCompleteAsync
                    try {
                        val flutter = FlutterEngine(app)
                        engine = flutter
                        ReminderAlarms.install(app, flutter, mapOf("id" to id, "time" to time)) {
                            handler.removeCallbacks(finish)
                            handler.post(finish)
                        }
                        MethodChannel(flutter.dartExecutor.binaryMessenger, "sheket/usage").setMethodCallHandler { call, result ->
                            when (call.method) {
                                "hasPermission" -> result.success(UsageEventsReader.hasPermission(app))
                                "queryEvents" -> {
                                    val start = requireNotNull(call.argument<Number>("startMs")).toLong()
                                    val end = requireNotNull(call.argument<Number>("endMs")).toLong()
                                    result.success(UsageEventsReader.queryWire(app, start, end))
                                }
                                else -> result.notImplemented()
                            }
                        }
                        flutter.dartExecutor.executeDartEntrypoint(
                            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "runReminderAlarm"),
                        )
                    } catch (error: Exception) {
                        NativeErrorLog.record(app, "ReminderAlarmReceiver", error)
                        finish.run()
                    }
                }
            } catch (error: Exception) {
                NativeErrorLog.record(app, "ReminderAlarmReceiver", error)
                finish.run()
            }
        }
    }
}
