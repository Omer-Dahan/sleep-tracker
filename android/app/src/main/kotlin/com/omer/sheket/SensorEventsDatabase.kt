package com.omer.sheket

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase

/** Writes raw activity-recognition sensor events to the same local SQLite
 * file (`sheket.db`) that the Flutter side manages through sqflite, so both
 * sides read and write a single on-disk database. Only ever creates this one
 * table and never touches `nights`/`segments` or sqflite's own user_version,
 * so it can't trip sqflite's migration logic. */
object SensorEventsDatabase {
    private const val DB_NAME = "sheket.db"

    private const val CREATE_TABLE = """
        CREATE TABLE IF NOT EXISTS sensor_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            event_type TEXT NOT NULL,
            start_ms INTEGER,
            end_ms INTEGER,
            status INTEGER,
            confidence INTEGER,
            motion INTEGER,
            light INTEGER,
            received_at INTEGER NOT NULL
        )
    """

    fun insertSleepSegment(context: Context, startMs: Long, endMs: Long, status: Int) {
        insert(context) {
            put("event_type", "sleep_segment")
            put("start_ms", startMs)
            put("end_ms", endMs)
            put("status", status)
        }
    }

    fun insertSleepClassify(context: Context, timestampMs: Long, confidence: Int, motion: Int, light: Int) {
        insert(context) {
            put("event_type", "sleep_classify")
            put("start_ms", timestampMs)
            put("confidence", confidence)
            put("motion", motion)
            put("light", light)
        }
    }

    private fun insert(context: Context, fill: ContentValues.() -> Unit) {
        val path = context.getDatabasePath(DB_NAME).path
        val db = SQLiteDatabase.openOrCreateDatabase(path, null)
        try {
            db.execSQL(CREATE_TABLE)
            val values = ContentValues().apply {
                put("received_at", System.currentTimeMillis())
                fill()
            }
            db.insert("sensor_events", null, values)
        } finally {
            db.close()
        }
    }
}
