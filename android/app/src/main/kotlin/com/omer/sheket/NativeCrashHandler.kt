package com.omer.sheket

import android.content.Context
import android.util.Log
import java.io.File
import java.time.Instant

private const val LOG_FILE_NAME = "last_native_error.txt"

/** Installs a default uncaught-exception handler that records the crash to
 * [LOG_FILE_NAME] in the app files directory before handing off to whatever
 * handler was previously registered, so the process still terminates through
 * its normal (single) path instead of being double-handled. */
object NativeCrashHandler {
    fun install(context: Context) {
        val appContext = context.applicationContext
        val previousHandler = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
            try {
                writeCrashLog(appContext, thread, throwable)
            } catch (_: Exception) {
                // Logging must never prevent the crash from propagating.
            }
            previousHandler?.uncaughtException(thread, throwable)
        }
    }

    fun readLastError(context: Context): String? {
        val file = File(context.applicationContext.filesDir, LOG_FILE_NAME)
        return if (file.exists()) file.readText() else null
    }

    fun clearLastError(context: Context) {
        val file = File(context.applicationContext.filesDir, LOG_FILE_NAME)
        if (file.exists()) file.delete()
    }

    private fun writeCrashLog(context: Context, thread: Thread, throwable: Throwable) {
        val file = File(context.filesDir, LOG_FILE_NAME)
        val stackTrace = Log.getStackTraceString(throwable)
        val entry = "${Instant.now()} [thread=${thread.name}]\n$stackTrace\n"
        file.appendText(entry)
    }
}
