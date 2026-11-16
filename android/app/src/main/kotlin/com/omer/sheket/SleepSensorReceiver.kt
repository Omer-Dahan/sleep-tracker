package com.omer.sheket

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.google.android.gms.location.SleepClassifyEvent
import com.google.android.gms.location.SleepSegmentEvent

/** Receives [SleepSegmentEvent] and [SleepClassifyEvent] broadcasts delivered
 * by the Activity Recognition Sleep API (registered from [MainActivity]) and
 * persists every event to the `sensor_events` table via
 * [SensorEventsDatabase], without reading or interpreting them. */
class SleepSensorReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        try {
            if (SleepSegmentEvent.hasEvents(intent)) {
                for (event in SleepSegmentEvent.extractEvents(intent)) {
                    SensorEventsDatabase.insertSleepSegment(
                        context,
                        event.startTimeMillis,
                        event.endTimeMillis,
                        event.status,
                    )
                }
            }
            if (SleepClassifyEvent.hasEvents(intent)) {
                for (event in SleepClassifyEvent.extractEvents(intent)) {
                    SensorEventsDatabase.insertSleepClassify(
                        context,
                        event.timestampMillis,
                        event.confidence,
                        event.motion,
                        event.light,
                    )
                }
            }
        } catch (e: Exception) {
            NativeErrorLog.record(context, "SleepSensorReceiver", e)
        }
    }
}
