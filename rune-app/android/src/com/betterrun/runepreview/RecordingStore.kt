package com.betterrun.runepreview

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.os.SystemClock
import org.json.JSONArray
import org.json.JSONObject
import java.util.TimeZone
import java.util.UUID
import kotlin.math.abs

internal fun json(vararg values: Pair<String, Any?>) = JSONObject().apply {
    values.forEach { (name, value) -> put(name, value) }
}

internal data class Mark(val utc: Double, val uptime: Double, val epoch: String) {
    fun encode() = json("utc" to utc, "uptime" to uptime, "epoch" to epoch)

    companion object {
        private val processEpoch = UUID.randomUUID().toString()

        fun now() = Mark(
            System.currentTimeMillis() / 1000.0,
            SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0,
            processEpoch,
        )

        fun decode(value: JSONObject) = Mark(
            value.getDouble("utc"), value.getDouble("uptime"), value.getString("epoch"),
        )
    }
}

internal data class Run(val body: JSONObject) {
    val id: String get() = body.getJSONObject("id").getString("value")
    val state: String get() = body.getString("state")
    val activeSeconds: Double get() = body.getDouble("activeSeconds")
    val startedAt: Double get() = body.getDouble("startedAt")
    val checkpoint: Mark get() = Mark.decode(body.getJSONObject("checkpoint"))
    val source: JSONObject? get() = body.getJSONObject("heartRate").optJSONObject("source")?.getJSONObject("_0")

    fun next(state: String, at: Mark, activeFrom: Mark? = null, beginInterval: Boolean = false): Run {
        val next = JSONObject(body.toString())
        val intervals = next.getJSONArray("intervals")
        if (activeFrom != null && intervals.length() > 0) {
            val interval = intervals.getJSONObject(intervals.length() - 1)
            val seconds = if (at.epoch == activeFrom.epoch) (at.uptime - activeFrom.uptime).coerceAtLeast(0.0) else 0.0
            interval.put("seconds", seconds)
            interval.put("clockAmbiguous", at.epoch != activeFrom.epoch || abs(at.utc - activeFrom.utc - seconds) > 2.0)
            if (state != "recording") interval.put("end", at.utc)
        }
        if (beginInterval) {
            intervals.put(json("start" to at.utc, "seconds" to 0.0, "clockAmbiguous" to false))
        }
        val elapsed = (0 until intervals.length()).sumOf { intervals.getJSONObject(it).getDouble("seconds") }
        next.put("activeSeconds", elapsed).put("checkpoint", at.encode()).put("state", state)
        next.put("revision", body.getInt("revision") + 1)
        if (state == "recording") next.remove("endedAt")
        if (state in listOf("reviewing", "interrupted", "saved", "discarded") && !next.has("endedAt")) {
            next.put("endedAt", at.utc)
        }
        return Run(next)
    }

    fun recover(): Run {
        val next = next("interrupted", checkpoint)
        val intervals = next.body.getJSONArray("intervals")
        if (intervals.length() > 0) {
            val last = intervals.getJSONObject(intervals.length() - 1)
            if (!last.has("end")) last.put("end", checkpoint.utc)
        }
        return next
    }

    companion object {
        fun start(at: Mark, source: JSONObject?): Run {
            val choice = if (source == null) json("gpsOnly" to JSONObject()) else json("source" to json("_0" to source))
            return Run(json(
                "id" to json("value" to UUID.randomUUID().toString()),
                "generation" to UUID.randomUUID().toString(),
                "startedAt" to at.utc,
                "localOffsetSeconds" to TimeZone.getDefault().getOffset((at.utc * 1000).toLong()) / 1000,
                "appVersion" to "rune-android-preview",
                "formatVersion" to 2,
                "heartRate" to choice,
                "intervals" to JSONArray(),
                "revision" to 0,
            )).next("recording", at, beginInterval = true)
        }
    }
}

/** All writes are owned by the capture worker. Commit the evidence, checkpoint and run together. */
internal class RecordingStore(context: Context) : SQLiteOpenHelper(context, "recordings.sqlite", null, 1) {
    init { setWriteAheadLoggingEnabled(true) }

    override fun onConfigure(db: SQLiteDatabase) {
        db.setForeignKeyConstraintsEnabled(true)
        db.execSQL("PRAGMA synchronous = FULL")
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE runs (
                sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                id TEXT NOT NULL UNIQUE,
                state TEXT NOT NULL,
                body TEXT NOT NULL
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE evidence (
                sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                run_id TEXT NOT NULL REFERENCES runs(id),
                kind TEXT NOT NULL,
                id TEXT NOT NULL,
                body TEXT NOT NULL,
                UNIQUE(run_id, kind, id)
            )
        """.trimIndent())
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        error("Unsupported recording database upgrade $oldVersion to $newVersion")
    }

    fun latest(): Run? = readableDatabase.rawQuery("SELECT body FROM runs ORDER BY sequence DESC LIMIT 1", null).use {
        if (it.moveToFirst()) Run(JSONObject(it.getString(0))) else null
    }

    fun saved(): List<Run> = readableDatabase.rawQuery("SELECT body FROM runs WHERE state = 'saved' ORDER BY sequence DESC", null).use {
        buildList { while (it.moveToNext()) add(Run(JSONObject(it.getString(0)))) }
    }

    fun inspect(id: String): JSONObject? {
        val run = readableDatabase.rawQuery("SELECT body FROM runs WHERE id = ?", arrayOf(id)).use {
            if (it.moveToFirst()) JSONObject(it.getString(0)) else return null
        }
        val result = json("run" to run)
        for (kind in listOf("locations", "heartRates", "events", "checkpoints")) {
            val rows = JSONArray()
            readableDatabase.rawQuery(
                "SELECT body FROM evidence WHERE run_id = ? AND kind = ? ORDER BY sequence", arrayOf(id, kind),
            ).use { while (it.moveToNext()) rows.put(JSONObject(it.getString(0))) }
            result.put(kind, rows)
        }
        return result
    }

    fun commit(run: Run, observation: Pair<String, JSONObject>? = null, event: String? = null, checkpoint: Boolean = false) {
        val db = writableDatabase
        db.beginTransaction()
        try {
            val changes = ContentValues().apply {
                put("state", run.state)
                put("body", run.body.toString())
            }
            if (db.update("runs", changes, "id = ?", arrayOf(run.id)) == 0) {
                changes.put("id", run.id)
                db.insertOrThrow("runs", null, changes)
            }
            if (observation != null) {
                val (kind, body) = observation
                insertEvidence(db, run.id, kind, body.getString("id"), body)
            }
            if (event != null) {
                val id = UUID.randomUUID().toString()
                insertEvidence(db, run.id, "events", id, json("id" to id, "at" to Mark.now().encode(), "kind" to event, "detail" to ""))
            }
            if (checkpoint) {
                val mark = run.checkpoint.encode()
                insertEvidence(db, run.id, "checkpoints", run.body.getInt("revision").toString(), json(
                    "at" to mark, "state" to run.state, "activeSeconds" to run.activeSeconds,
                ))
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    private fun insertEvidence(db: SQLiteDatabase, run: String, kind: String, id: String, body: JSONObject) {
        val values = ContentValues().apply {
            put("run_id", run)
            put("kind", kind)
            put("id", id)
            put("body", body.toString())
        }
        db.insertWithOnConflict("evidence", null, values, SQLiteDatabase.CONFLICT_IGNORE)
    }
}
