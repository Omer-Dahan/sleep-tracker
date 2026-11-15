package com.omer.sheket

import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Intent
import android.os.Process
import android.provider.Settings
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.metadata.Metadata
import androidx.lifecycle.lifecycleScope
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.time.Instant
import kotlinx.coroutines.launch

class MainActivity : FlutterActivity() {
    companion object {
        private const val HEALTH_PERMISSION_REQUEST_CODE = 9001
    }

    private val channelName = "sheket/usage"
    private val healthChannelName = "sheket/health"
    private val writeSleepPermission =
        setOf(androidx.health.connect.client.permission.HealthPermission.getWritePermission(SleepSessionRecord::class))

    private val permissionContract = PermissionController.createRequestPermissionResultContract()

    private var pendingNights: List<Pair<Long, Long>>? = null
    private var pendingResult: MethodChannel.Result? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != HEALTH_PERMISSION_REQUEST_CODE) return
        val granted = permissionContract.parseResult(resultCode, data)
        val nights = pendingNights
        val result = pendingResult
        pendingNights = null
        pendingResult = null
        if (nights == null || result == null) return
        if (!granted.containsAll(writeSleepPermission)) {
            result.error("permission_denied", "Health Connect sleep write permission denied", null)
            return
        }
        writeNights(nights, result)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasPermission" -> result.success(hasUsagePermission())
                "openSettings" -> {
                    startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(null)
                }
                "queryEvents" -> {
                    val startMs = (call.argument<Number>("startMs"))?.toLong()
                    val endMs = (call.argument<Number>("endMs"))?.toLong()
                    if (startMs == null || endMs == null) {
                        result.error("bad_args", "startMs and endMs are required", null)
                    } else {
                        result.success(queryScreenEvents(startMs, endMs))
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, healthChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "writeNights" -> {
                    @Suppress("UNCHECKED_CAST")
                    val rawNights = call.argument<List<Map<String, Any>>>("nights")
                    if (rawNights == null) {
                        result.error("bad_args", "nights is required", null)
                        return@setMethodCallHandler
                    }
                    val nights = rawNights.mapNotNull { night ->
                        val startMs = (night["startMs"] as? Number)?.toLong()
                        val endMs = (night["endMs"] as? Number)?.toLong()
                        if (startMs == null || endMs == null) null else startMs to endMs
                    }
                    requestPermissionsThenWrite(nights, result)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun requestPermissionsThenWrite(nights: List<Pair<Long, Long>>, result: MethodChannel.Result) {
        if (HealthConnectClient.getSdkStatus(this) != HealthConnectClient.SDK_AVAILABLE) {
            result.error("unavailable", "Health Connect is not available on this device", null)
            return
        }
        val client = HealthConnectClient.getOrCreate(this)
        lifecycleScope.launch {
            val granted = client.permissionController.getGrantedPermissions()
            if (granted.containsAll(writeSleepPermission)) {
                writeNights(nights, result)
            } else {
                pendingNights = nights
                pendingResult = result
                startActivityForResult(
                    permissionContract.createIntent(this@MainActivity, writeSleepPermission),
                    HEALTH_PERMISSION_REQUEST_CODE,
                )
            }
        }
    }

    private fun writeNights(nights: List<Pair<Long, Long>>, result: MethodChannel.Result) {
        val client = HealthConnectClient.getOrCreate(this)
        lifecycleScope.launch {
            try {
                val records = nights.map { (startMs, endMs) ->
                    SleepSessionRecord(
                        startTime = Instant.ofEpochMilli(startMs),
                        startZoneOffset = null,
                        endTime = Instant.ofEpochMilli(endMs),
                        endZoneOffset = null,
                        metadata = Metadata.manualEntry(),
                    )
                }
                client.insertRecords(records)
                result.success(records.size)
            } catch (e: Exception) {
                result.error("write_failed", e.message, null)
            }
        }
    }

    private fun hasUsagePermission(): Boolean {
        val appOps = getSystemService(APP_OPS_SERVICE) as AppOpsManager
        val mode = appOps.checkOpNoThrow(
            AppOpsManager.OPSTR_GET_USAGE_STATS,
            Process.myUid(),
            packageName,
        )
        return mode == AppOpsManager.MODE_ALLOWED
    }

    private fun queryScreenEvents(startMs: Long, endMs: Long): List<Map<String, Any>> {
        val usageStatsManager = getSystemService(USAGE_STATS_SERVICE) as UsageStatsManager
        val events = usageStatsManager.queryEvents(startMs, endMs)
        val result = mutableListOf<Map<String, Any>>()
        val event = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(event)
            val type = when (event.eventType) {
                UsageEvents.Event.DEVICE_SHUTDOWN -> "DEVICE_SHUTDOWN"
                UsageEvents.Event.SCREEN_INTERACTIVE -> "SCREEN_INTERACTIVE"
                UsageEvents.Event.SCREEN_NON_INTERACTIVE -> "SCREEN_NON_INTERACTIVE"
                UsageEvents.Event.KEYGUARD_SHOWN -> "KEYGUARD_SHOWN"
                UsageEvents.Event.KEYGUARD_HIDDEN -> "KEYGUARD_HIDDEN"
                else -> null
            } ?: continue
            result.add(mapOf("type" to type, "ts" to event.timeStamp))
        }
        result.sortBy { it["ts"] as Long }
        return result
    }
}
