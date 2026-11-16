package com.omer.sheket

import android.content.Context
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import java.time.Duration

private const val UNIQUE_WORK_NAME = "night_capture_periodic"

/** Schedules [NightCaptureWorker] to run every 6 hours (15 minute flex), so
 * nights get recorded without the app needing to be opened. */
object SleepCaptureScheduler {
    fun schedule(context: Context) {
        try {
            // WorkManager ANDs every constraint together, it can't express
            // "charging OR idle". A hard requiresCharging/requiresDeviceIdle
            // constraint could then stall the job past the 24-hour window on
            // a phone that's never plugged in or ever briefly idle.
            // requiresBatteryNotLow only skips the run in the one state
            // (critically low battery) where running actually matters for
            // battery cost, and is almost always true otherwise, so the
            // 6-hour period still guarantees a run well inside 24 hours.
            val constraints = Constraints.Builder()
                .setRequiresBatteryNotLow(true)
                .build()
            val request = PeriodicWorkRequestBuilder<NightCaptureWorker>(
                Duration.ofHours(6),
                Duration.ofMinutes(15),
            )
                .setConstraints(constraints)
                .build()
            WorkManager.getInstance(context)
                .enqueueUniquePeriodicWork(UNIQUE_WORK_NAME, ExistingPeriodicWorkPolicy.KEEP, request)
        } catch (e: Exception) {
            NativeErrorLog.record(context, "SleepCaptureScheduler", e)
        }
    }
}
