package com.omer.sheket

import android.content.Context
import android.util.Log
import java.time.Instant

private const val PREFS_NAME = "sheket_error_log"
private const val KEY_ENTRIES = "entries"
private const val MAX_ENTRIES = 20

/** Captures native exceptions that are caught instead of being allowed to
 * crash the process, so they stay inspectable after logcat has rotated. */
object NativeErrorLog {
    fun record(context: Context, tag: String, error: Throwable) {
        Log.e(tag, "Caught error, app kept alive", error)
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val entry = "${Instant.now()} [$tag] ${error.javaClass.simpleName}: ${error.message}"
            val existing = (prefs.getString(KEY_ENTRIES, "") ?: "").lines().filter { it.isNotBlank() }
            val updated = (existing + entry).takeLast(MAX_ENTRIES).joinToString("\n")
            prefs.edit().putString(KEY_ENTRIES, updated).apply()
        } catch (_: Exception) {
            // Logging must never itself throw.
        }
    }

    /** The recorded entries, oldest first, or null if there are none. */
    fun read(context: Context): String? =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_ENTRIES, null)
            ?.takeIf { it.isNotBlank() }
}
