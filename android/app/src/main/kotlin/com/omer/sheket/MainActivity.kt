package com.omer.sheket

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.metadata.Metadata
import androidx.lifecycle.lifecycleScope
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.location.ActivityRecognition
import com.google.android.gms.location.SleepSegmentRequest
import com.google.android.gms.tasks.Tasks
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.time.Instant
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.launch

class MainActivity : FlutterActivity() {
    companion object {
        private const val HEALTH_PERMISSION_REQUEST_CODE = 9001
        private const val HEALTH_CONNECT_PROVIDER_PACKAGE = "com.google.android.apps.healthdata"
        private const val ACTIVITY_RECOGNITION_PERMISSION_REQUEST_CODE = 9002
        private const val ACTIVITY_RECOGNITION_PERMISSION = "android.permission.ACTIVITY_RECOGNITION"
        private const val SLEEP_REGISTER_TIMEOUT_SECONDS = 4L

        // Must stay identical to napAlarmChannelName in lib/core/nap_alarm_channel.dart.
        private const val NAP_ALARM_METHOD_CHANNEL = "com.omer.sheket/nap_alarm"

        // Legacy name the Dart side used before it adopted the shared constant above;
        // kept registered so a stale build still arms the alarm.
        private const val NAP_ALARM_METHOD_CHANNEL_LEGACY = "sheket/nap_timer"
    }

    private var napAlarm: NapAlarm? = null

    /** Wraps a [MethodChannel.Result] so it can only ever be replied to once. */
    private class OneShotResult(private val result: MethodChannel.Result) {
        private val replied = AtomicBoolean(false)

        fun success(data: Any?) {
            if (replied.compareAndSet(false, true)) {
                result.success(data)
            }
        }

        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            if (replied.compareAndSet(false, true)) {
                result.error(errorCode, errorMessage, errorDetails)
            }
        }
    }

    private val channelName = "sheket/usage"
    private val healthChannelName = "sheket/health"
    private val diagnosticsChannelName = "sheket/diagnostics"
    private val sensorsChannelName = "sheket/sensors"
    private val writeSleepPermission =
        setOf(androidx.health.connect.client.permission.HealthPermission.getWritePermission(SleepSessionRecord::class))

    private val permissionContract = PermissionController.createRequestPermissionResultContract()

    private var pendingNights: List<Pair<Long, Long>>? = null
    private var pendingResult: OneShotResult? = null
    private var pendingSensorResult: OneShotResult? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        SleepCaptureScheduler.schedule(this)
        handleNapDebugIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleNapDebugIntent(intent)
    }

    /** adb shell am start -a com.omer.sheket.DEBUG_NAP_ARM --ei minutes 2 -n com.omer.sheket/.MainActivity */
    private fun handleNapDebugIntent(intent: Intent?) {
        val napAlarm = this.napAlarm ?: return
        val method = when (intent?.action) {
            "com.omer.sheket.DEBUG_NAP_ARM" -> "armNapTimer"
            "com.omer.sheket.DEBUG_NAP_SHOW_NOW" -> "showNapAlarmNow"
            "com.omer.sheket.DEBUG_NAP_CANCEL" -> "cancelNapTimer"
            else -> return
        }
        val minutes = intent?.getIntExtra("minutes", 2) ?: 2
        napAlarm.handle(MethodCall(method, mapOf("minutes" to minutes)), object : MethodChannel.Result {
            override fun success(result: Any?) {
                android.util.Log.i("NapAlarmDebug", "$method -> $result")
            }
            override fun error(code: String, message: String?, details: Any?) {
                android.util.Log.e("NapAlarmDebug", "$method failed: $code $message")
            }
            override fun notImplemented() = Unit
        })
    }

    override fun onDestroy() {
        // A permission dialog still open when the activity goes away will never
        // deliver onRequestPermissionsResult to this instance.
        pendingSensorResult?.error("cancelled", "Activity recognition permission request was interrupted", null)
        pendingSensorResult = null
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != HEALTH_PERMISSION_REQUEST_CODE) return
        val nights = pendingNights
        val result = pendingResult
        pendingNights = null
        pendingResult = null
        if (nights == null || result == null) return

        if (resultCode != RESULT_OK || data == null) {
            NativeErrorLog.record(
                this,
                "MainActivity",
                IllegalStateException("Health Connect permission flow cancelled: resultCode=$resultCode"),
            )
            result.error("cancelled", "Health Connect permission request was cancelled", null)
            return
        }

        val granted = try {
            permissionContract.parseResult(resultCode, data)
        } catch (e: Exception) {
            NativeErrorLog.record(this, "MainActivity", e)
            result.error("permission_denied", "Failed to parse Health Connect permission result", null)
            return
        }

        if (granted.isEmpty() || !granted.containsAll(writeSleepPermission)) {
            NativeErrorLog.record(
                this,
                "MainActivity",
                IllegalStateException("Health Connect sleep write permission denied"),
            )
            result.error("permission_denied", "Health Connect sleep write permission denied", null)
            return
        }

        writeNights(nights, result)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != ACTIVITY_RECOGNITION_PERMISSION_REQUEST_CODE) return
        val result = pendingSensorResult
        pendingSensorResult = null
        if (result == null) return

        if (grantResults.isEmpty()) {
            result.error("cancelled", "Activity recognition permission request was cancelled", null)
            return
        }
        if (grantResults[0] != PackageManager.PERMISSION_GRANTED) {
            result.error("permission_denied", "Activity recognition permission denied", null)
            return
        }
        registerSleepSensorUpdates(result)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val clockAlarm = ClockAlarm(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.omer.sheket/alarm")
            .setMethodCallHandler(clockAlarm::handle)
        val napAlarm = NapAlarm(this)
        this.napAlarm = napAlarm
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NAP_ALARM_METHOD_CHANNEL)
            .setMethodCallHandler(napAlarm::handle)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NAP_ALARM_METHOD_CHANNEL_LEGACY)
            .setMethodCallHandler(napAlarm::handle)
        ReminderAlarms.install(this, flutterEngine)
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
                        try {
                            result.success(queryScreenEvents(startMs, endMs))
                        } catch (e: Exception) {
                            NativeErrorLog.record(this, "MainActivity", e)
                            result.error("query_failed", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sheket/reminders").setMethodCallHandler { call, result ->
            if (call.method == "notificationDiagnostics") {
                try {
                    result.success(notificationDiagnostics())
                } catch (e: Exception) {
                    NativeErrorLog.record(this, "MainActivity", e)
                    result.error("diagnostics_failed", e.message, null)
                }
                return@setMethodCallHandler
            }
            val appUri = Uri.fromParts("package", packageName, null)
            val intent = when (call.method) {
                "openNotificationSettings" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                } else {
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, appUri)
                }
                "openExactAlarmSettings" -> Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, appUri)
                else -> {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
            }
            try {
                startActivity(intent)
                result.success(null)
            } catch (e: Exception) {
                NativeErrorLog.record(this, "MainActivity", e)
                result.error("reminder_settings_failed", e.message, null)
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
                    requestPermissionsThenWrite(nights, OneShotResult(result))
                }
                "healthConnectStatus" -> {
                    try {
                        result.success(healthConnectStatus())
                    } catch (e: Exception) {
                        NativeErrorLog.record(this, "MainActivity", e)
                        result.error("status_failed", e.message, null)
                    }
                }
                "openHealthConnectStore" -> {
                    try {
                        openHealthConnectStore()
                        result.success(null)
                    } catch (e: Exception) {
                        NativeErrorLog.record(this, "MainActivity", e)
                        result.error("store_open_failed", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, diagnosticsChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "readNativeError" -> {
                    try {
                        result.success(NativeCrashHandler.readLastError(this))
                    } catch (e: Exception) {
                        NativeErrorLog.record(this, "MainActivity", e)
                        result.error("read_failed", e.message, null)
                    }
                }
                "readErrorLog" -> {
                    try {
                        result.success(NativeErrorLog.read(this))
                    } catch (e: Exception) {
                        NativeErrorLog.record(this, "MainActivity", e)
                        result.error("read_failed", e.message, null)
                    }
                }
                "clearNativeError" -> {
                    try {
                        NativeCrashHandler.clearLastError(this)
                        result.success(null)
                    } catch (e: Exception) {
                        NativeErrorLog.record(this, "MainActivity", e)
                        result.error("clear_failed", e.message, null)
                    }
                }
                "appVersion" -> {
                    try {
                        result.success(appVersion())
                    } catch (e: Exception) {
                        NativeErrorLog.record(this, "MainActivity", e)
                        result.error("version_failed", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, sensorsChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasPermission" -> {
                    try {
                        result.success(hasActivityRecognitionPermission())
                    } catch (e: Exception) {
                        NativeErrorLog.record(this, "MainActivity", e)
                        result.error("request_failed", e.message, null)
                    }
                }
                "register" -> requestSensorPermissionThenRegister(OneShotResult(result))
                "unregister" -> {
                    // Turning the feature off must stop the Sleep API
                    // registration, not just the local flag, or the broadcast
                    // receiver (and the battery cost behind it) keeps running
                    // forever. Best effort and fire-and-forget: a failure
                    // here must not block the user from turning the feature
                    // off, so it's logged rather than replied as an error.
                    unregisterSleepSensorUpdates()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private val notificationChannelIds = listOf("evening_reminder", "wake_alarm", "nap_alarm")

    private fun notificationDiagnostics(): Map<String, Any?> {
        val notifications = getSystemService(NotificationManager::class.java)
        val alarms = getSystemService(AlarmManager::class.java)
        val fullScreenAllowed = if (Build.VERSION.SDK_INT >= 34) notifications.canUseFullScreenIntent() else true
        val exactAlarmAllowed = Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()
        val channels = notificationChannelIds.associateWith { channelImportance(notifications, it) }
        return mapOf(
            "androidRelease" to Build.VERSION.RELEASE,
            "androidSdk" to Build.VERSION.SDK_INT,
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "notificationsEnabled" to notifications.areNotificationsEnabled(),
            "exactAlarmAllowed" to exactAlarmAllowed,
            "fullScreenIntentAllowed" to fullScreenAllowed,
            "channels" to channels,
        )
    }

    private fun channelImportance(notifications: NotificationManager, channelId: String): String {
        val channel = notifications.getNotificationChannel(channelId) ?: return "unknown"
        return when (channel.importance) {
            NotificationManager.IMPORTANCE_NONE -> "blocked"
            NotificationManager.IMPORTANCE_MIN -> "min"
            NotificationManager.IMPORTANCE_LOW -> "low"
            NotificationManager.IMPORTANCE_DEFAULT -> "default"
            NotificationManager.IMPORTANCE_HIGH -> "high"
            NotificationManager.IMPORTANCE_MAX -> "max"
            else -> "unknown"
        }
    }

    private fun appVersion(): String {
        val packageInfo = packageManager.getPackageInfo(packageName, 0)
        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            packageInfo.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            packageInfo.versionCode.toLong()
        }
        return "${packageInfo.versionName}+$versionCode"
    }

    private fun requestPermissionsThenWrite(nights: List<Pair<Long, Long>>, result: OneShotResult) {
        val sdkErrorCode = sdkStatusErrorCode(HealthConnectClient.getSdkStatus(this))
        if (sdkErrorCode != null) {
            result.error(sdkErrorCode, "Health Connect is not available on this device", null)
            return
        }
        val exceptionHandler = CoroutineExceptionHandler { _, throwable ->
            NativeErrorLog.record(this, "MainActivity", throwable)
            result.error("permission_check_failed", throwable.message, null)
        }
        val client = HealthConnectClient.getOrCreate(this)
        lifecycleScope.launch(exceptionHandler) {
            try {
                val granted = client.permissionController.getGrantedPermissions()
                if (granted.containsAll(writeSleepPermission)) {
                    writeNights(nights, result)
                } else {
                    try {
                        val intent = permissionContract.createIntent(this@MainActivity, writeSleepPermission)
                        val resolved = packageManager.queryIntentActivities(
                            intent,
                            android.content.pm.PackageManager.MATCH_DEFAULT_ONLY,
                        )
                        if (resolved.isEmpty()) {
                            result.error("hc_no_permission_screen", "No Health Connect permission screen on this device", null)
                            return@launch
                        }
                        pendingNights = nights
                        pendingResult = result
                        startActivityForResult(intent, HEALTH_PERMISSION_REQUEST_CODE)
                    } catch (e: android.content.ActivityNotFoundException) {
                        pendingNights = null
                        pendingResult = null
                        NativeErrorLog.record(this@MainActivity, "MainActivity", e)
                        result.error("hc_no_permission_screen", "No Health Connect permission screen on this device", null)
                    } catch (e: Exception) {
                        pendingNights = null
                        pendingResult = null
                        NativeErrorLog.record(this@MainActivity, "MainActivity", e)
                        result.error("permission_request_failed", e.message, null)
                    }
                }
            } catch (e: Exception) {
                NativeErrorLog.record(this@MainActivity, "MainActivity", e)
                result.error("permission_check_failed", e.message, null)
            }
        }
    }

    private fun writeNights(nights: List<Pair<Long, Long>>, result: OneShotResult) {
        val exceptionHandler = CoroutineExceptionHandler { _, throwable ->
            NativeErrorLog.record(this, "MainActivity", throwable)
            result.error("write_failed", throwable.message, null)
        }
        lifecycleScope.launch(exceptionHandler) {
            try {
                val sdkErrorCode = sdkStatusErrorCode(HealthConnectClient.getSdkStatus(this@MainActivity))
                if (sdkErrorCode != null) {
                    result.error(sdkErrorCode, "Health Connect is not available on this device", null)
                    return@launch
                }
                val client = HealthConnectClient.getOrCreate(this@MainActivity)
                val records = nights.map { (startMs, endMs) ->
                    val startInstant = Instant.ofEpochMilli(startMs)
                    val endInstant = Instant.ofEpochMilli(endMs)
                    SleepSessionRecord(
                        startTime = startInstant,
                        startZoneOffset = zoneOffsetFor(startInstant),
                        endTime = endInstant,
                        endZoneOffset = zoneOffsetFor(endInstant),
                        metadata = Metadata.manualEntry(),
                    )
                }
                client.insertRecords(records)
                result.success(records.size)
            } catch (e: Exception) {
                NativeErrorLog.record(this@MainActivity, "MainActivity", e)
                result.error("write_failed", e.message, null)
            }
        }
    }

    private fun sdkStatusErrorCode(status: Int): String? = when (status) {
        HealthConnectClient.SDK_AVAILABLE -> null
        HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED -> "hc_update_required"
        else -> "hc_missing"
    }

    private fun healthConnectStatus(): Map<String, Any> {
        val status = HealthConnectClient.getSdkStatus(this)
        val installed = try {
            packageManager.getPackageInfo(HEALTH_CONNECT_PROVIDER_PACKAGE, 0)
            true
        } catch (e: android.content.pm.PackageManager.NameNotFoundException) {
            false
        }
        return mapOf("status" to status, "providerInstalled" to installed, "sdkInt" to Build.VERSION.SDK_INT)
    }

    private fun openHealthConnectStore() {
        val providerPackage = HEALTH_CONNECT_PROVIDER_PACKAGE
        val marketIntent = Intent(
            Intent.ACTION_VIEW,
            android.net.Uri.parse("market://details?id=$providerPackage"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            startActivity(marketIntent)
        } catch (e: android.content.ActivityNotFoundException) {
            val webIntent = Intent(
                Intent.ACTION_VIEW,
                android.net.Uri.parse("https://play.google.com/store/apps/details?id=$providerPackage"),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(webIntent)
        }
    }

    private fun hasUsagePermission(): Boolean {
        return UsageEventsReader.hasPermission(this)
    }

    private fun queryScreenEvents(startMs: Long, endMs: Long): List<Map<String, Any>> =
        UsageEventsReader.queryWire(this, startMs, endMs)

    private fun hasActivityRecognitionPermission(): Boolean =
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            true
        } else {
            ContextCompat.checkSelfPermission(this, ACTIVITY_RECOGNITION_PERMISSION) ==
                PackageManager.PERMISSION_GRANTED
        }

    private fun requestSensorPermissionThenRegister(result: OneShotResult) {
        if (GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(this) != ConnectionResult.SUCCESS) {
            result.error("unavailable", "Google Play services is not available on this device", null)
            return
        }
        if (hasActivityRecognitionPermission()) {
            registerSleepSensorUpdates(result)
            return
        }
        // A previous request whose dialog never came back gets a reply now
        // instead of being dropped.
        pendingSensorResult?.error("cancelled", "Superseded by a newer activity recognition request", null)
        pendingSensorResult = result
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(ACTIVITY_RECOGNITION_PERMISSION),
                ACTIVITY_RECOGNITION_PERMISSION_REQUEST_CODE,
            )
        } catch (e: Exception) {
            pendingSensorResult = null
            NativeErrorLog.record(this, "MainActivity", e)
            result.error("request_failed", e.message, null)
        }
    }

    private fun registerSleepSensorUpdates(result: OneShotResult) {
        try {
            val intent = Intent(this, SleepSensorReceiver::class.java)
            val pendingIntent = PendingIntent.getBroadcast(
                this,
                0,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            )
            val task = ActivityRecognition.getClient(this)
                .requestSleepSegmentUpdates(pendingIntent, SleepSegmentRequest.getDefaultSleepSegmentRequest())
            // Tasks.await blocks, so it can't run on the main thread; the reply
            // is posted back to it. A Play services task that stays pending
            // turns into a typed "unavailable" after the timeout.
            thread(name = "sleep-sensor-register") {
                val failure: Pair<String, String?>? = try {
                    Tasks.await(task, SLEEP_REGISTER_TIMEOUT_SECONDS, TimeUnit.SECONDS)
                    null
                } catch (e: TimeoutException) {
                    "unavailable" to "Timed out waiting for Google Play services"
                } catch (e: ExecutionException) {
                    NativeErrorLog.record(this, "MainActivity", e.cause ?: e)
                    "request_failed" to (e.cause?.message ?: e.message)
                } catch (e: InterruptedException) {
                    Thread.currentThread().interrupt()
                    "request_failed" to "Interrupted while registering for sleep updates"
                } catch (e: Exception) {
                    NativeErrorLog.record(this, "MainActivity", e)
                    "request_failed" to e.message
                }
                mainHandler.post {
                    if (failure == null) {
                        result.success(true)
                    } else {
                        result.error(failure.first, failure.second, null)
                    }
                }
            }
        } catch (e: NoClassDefFoundError) {
            NativeErrorLog.record(this, "MainActivity", RuntimeException(e))
            result.error("unavailable", "Activity recognition API is not available on this device", null)
        } catch (e: Exception) {
            NativeErrorLog.record(this, "MainActivity", e)
            result.error("request_failed", e.message, null)
        }
    }

    private fun unregisterSleepSensorUpdates() {
        try {
            val intent = Intent(this, SleepSensorReceiver::class.java)
            val pendingIntent = PendingIntent.getBroadcast(
                this,
                0,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            )
            ActivityRecognition.getClient(this)
                .removeSleepSegmentUpdates(pendingIntent)
                .addOnFailureListener { e -> NativeErrorLog.record(this, "MainActivity", e) }
        } catch (e: Exception) {
            NativeErrorLog.record(this, "MainActivity", e)
        }
    }
}
