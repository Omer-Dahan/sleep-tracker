package com.omer.sheket

import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context

enum class ScreenEventType {
    SCREEN_INTERACTIVE,
    SCREEN_NON_INTERACTIVE,
    KEYGUARD_SHOWN,
    KEYGUARD_HIDDEN,
    DEVICE_SHUTDOWN,
}

data class ScreenEvent(val type: ScreenEventType, val timestampMs: Long)

/** Reads screen/keyguard usage events from [UsageStatsManager], shared by the
 * foreground `queryEvents` channel call and the background capture worker. */
object UsageEventsReader {
    /** Cheap existence check: stops at the first event instead of draining
     * and parsing the whole cursor like [query] does, so a worker can bail
     * out before paying for a window with nothing in it. */
    fun hasAnyEvents(context: Context, startMs: Long, endMs: Long): Boolean {
        val usageStatsManager =
            context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        return usageStatsManager.queryEvents(startMs, endMs).hasNextEvent()
    }

    fun query(context: Context, startMs: Long, endMs: Long): List<ScreenEvent> {
        val usageStatsManager =
            context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val events = usageStatsManager.queryEvents(startMs, endMs)
        val result = mutableListOf<ScreenEvent>()
        val event = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(event)
            val type = when (event.eventType) {
                UsageEvents.Event.DEVICE_SHUTDOWN -> ScreenEventType.DEVICE_SHUTDOWN
                UsageEvents.Event.SCREEN_INTERACTIVE -> ScreenEventType.SCREEN_INTERACTIVE
                UsageEvents.Event.SCREEN_NON_INTERACTIVE -> ScreenEventType.SCREEN_NON_INTERACTIVE
                UsageEvents.Event.KEYGUARD_SHOWN -> ScreenEventType.KEYGUARD_SHOWN
                UsageEvents.Event.KEYGUARD_HIDDEN -> ScreenEventType.KEYGUARD_HIDDEN
                else -> null
            } ?: continue
            result.add(ScreenEvent(type, event.timeStamp))
        }
        result.sortBy { it.timestampMs }
        return result
    }
}
