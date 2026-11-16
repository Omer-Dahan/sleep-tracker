package com.omer.sheket

import android.content.Context
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.metadata.Metadata
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import java.time.Instant

private const val PREFS_NAME = "sheket_night_capture"
private const val KEY_LAST_CAPTURE_MS = "last_capture_ms"
private val defaultLookback = java.time.Duration.ofDays(30).toMillis()

/** Periodic background job: incrementally captures usage events since the
 * last run, detects a sleep window with [findSleepWindow], and (when found)
 * writes it to Health Connect. Runs without a foreground service. */
class NightCaptureWorker(appContext: Context, params: WorkerParameters) :
    CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        return try {
            val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val endMs = System.currentTimeMillis()
            val startMs = prefs.getLong(KEY_LAST_CAPTURE_MS, endMs - defaultLookback)
            if (startMs >= endMs) return Result.success()
            // An unused phone generates no usage events: skip the rest of
            // the run (and the Health Connect/prefs work below) entirely
            // instead of paying for a query, sort, and window scan that can
            // only come back empty.
            if (!UsageEventsReader.hasAnyEvents(applicationContext, startMs, endMs)) return Result.success()

            val events = UsageEventsReader.query(applicationContext, startMs, endMs)
            val window = findSleepWindow(events)
            if (window != null) {
                writeNightToHealthConnect(window)
            }

            prefs.edit().putLong(KEY_LAST_CAPTURE_MS, endMs).apply()
            Result.success()
        } catch (e: Exception) {
            NativeErrorLog.record(applicationContext, "NightCaptureWorker", e)
            Result.failure()
        }
    }

    private suspend fun writeNightToHealthConnect(window: SleepWindow) {
        if (HealthConnectClient.getSdkStatus(applicationContext) != HealthConnectClient.SDK_AVAILABLE) return
        val client = HealthConnectClient.getOrCreate(applicationContext)
        val writePermission =
            setOf(androidx.health.connect.client.permission.HealthPermission.getWritePermission(SleepSessionRecord::class))
        val granted = client.permissionController.getGrantedPermissions()
        if (!granted.containsAll(writePermission)) return

        val startInstant = Instant.ofEpochMilli(window.startMs)
        val endInstant = Instant.ofEpochMilli(window.endMs)
        client.insertRecords(
            listOf(
                SleepSessionRecord(
                    startTime = startInstant,
                    startZoneOffset = zoneOffsetFor(startInstant),
                    endTime = endInstant,
                    endZoneOffset = zoneOffsetFor(endInstant),
                    metadata = Metadata.manualEntry(),
                )
            )
        )
    }
}
