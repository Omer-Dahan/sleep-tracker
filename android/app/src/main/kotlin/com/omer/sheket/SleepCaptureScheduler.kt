package com.omer.sheket

import android.content.Context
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
            val request = PeriodicWorkRequestBuilder<NightCaptureWorker>(
                Duration.ofHours(6),
                Duration.ofMinutes(15),
            ).build()
            WorkManager.getInstance(context)
                .enqueueUniquePeriodicWork(UNIQUE_WORK_NAME, ExistingPeriodicWorkPolicy.KEEP, request)
        } catch (e: Exception) {
            NativeErrorLog.record(context, "SleepCaptureScheduler", e)
        }
    }
}
