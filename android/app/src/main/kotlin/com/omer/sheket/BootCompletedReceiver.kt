package com.omer.sheket

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Re-schedules the periodic night-capture work after a reboot, since
 * WorkManager's own jobs are cleared along with everything else on boot. */
class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        SleepCaptureScheduler.schedule(context)
        ReminderAlarms.restore(context)
        ReminderAlarmReceiver.runPlanner(context, 0, 0, goAsync())
    }
}
