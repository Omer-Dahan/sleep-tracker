package com.omer.sheket

import java.time.Duration
import java.time.Instant
import java.time.ZoneId

/** Port of `findSleepWindow` from lib/core/sleep_algorithm.dart,
 * used by [NightCaptureWorker] to detect a night from captured usage events. */
data class SleepWindow(val startMs: Long, val endMs: Long)

private val minSleepDuration: Duration = Duration.ofHours(3)
private val awakeningSplitThreshold: Duration = Duration.ofMinutes(20)

private fun startsInNightWindow(startMs: Long): Boolean {
    val hour = Instant.ofEpochMilli(startMs).atZone(ZoneId.systemDefault()).hour
    return hour >= 20 || hour < 4
}

private fun rawSegments(events: List<ScreenEvent>): List<SleepWindow> {
    val sorted = events.sortedBy { it.timestampMs }
    val segments = mutableListOf<SleepWindow>()

    var segStart: Long? = null
    var segEnd: Long? = null
    var offStart: Long? = null
    var lastScreenOn: Long? = null

    fun closeWindow(uncertain: Boolean = false) {
        val end = if (uncertain) lastScreenOn else segEnd
        val start = segStart
        if (start != null && end != null) segments.add(SleepWindow(start, end))
        segStart = null
        segEnd = null
        offStart = null
        lastScreenOn = null
    }

    var previousEventMs: Long? = null
    for (event in sorted) {
        val gap = previousEventMs?.let { event.timestampMs - it } ?: 0L
        if (event.type == ScreenEventType.DEVICE_SHUTDOWN || gap > Duration.ofHours(12).toMillis()) {
            closeWindow(uncertain = true)
        }
        previousEventMs = event.timestampMs
        when (event.type) {
            ScreenEventType.SCREEN_NON_INTERACTIVE -> {
                val currentSegEnd = segEnd
                if (currentSegEnd != null &&
                    event.timestampMs - currentSegEnd >= awakeningSplitThreshold.toMillis()
                ) {
                    closeWindow()
                }
                if (segStart == null) segStart = event.timestampMs
                if (offStart == null) offStart = event.timestampMs
            }
            ScreenEventType.SCREEN_INTERACTIVE -> {
                if (segStart != null) lastScreenOn = event.timestampMs
                if (offStart != null) {
                    segEnd = event.timestampMs
                    offStart = null
                }
            }
            ScreenEventType.DEVICE_SHUTDOWN,
            ScreenEventType.KEYGUARD_SHOWN,
            ScreenEventType.USER_INTERACTION,
            ScreenEventType.KEYGUARD_HIDDEN -> Unit
        }
    }
    closeWindow(uncertain = offStart != null)

    return segments
}

/** The longest SCREEN_OFF-to-SCREEN_ON gap that starts between 20:00 and 04:00
 * local time and lasts at least 3 hours, or null if no segment qualifies. */
fun findSleepWindow(events: List<ScreenEvent>): SleepWindow? {
    return rawSegments(events)
        .filter { startsInNightWindow(it.startMs) && it.endMs - it.startMs >= minSleepDuration.toMillis() }
        .maxByOrNull { it.endMs - it.startMs }
}
