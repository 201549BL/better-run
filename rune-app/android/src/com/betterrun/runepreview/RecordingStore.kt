package com.betterrun.runepreview

import android.content.ContentValues
import android.content.Context
import android.database.DatabaseErrorHandler
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteDatabaseCorruptException
import android.database.sqlite.SQLiteException
import android.database.sqlite.SQLiteFullException
import android.database.sqlite.SQLiteOpenHelper
import android.os.SystemClock
import com.betterrun.runepreview.recorder.DamagedRecordings
import com.betterrun.runepreview.recorder.Mark
import com.betterrun.runepreview.recorder.ReadRuns
import com.betterrun.runepreview.recorder.Reading
import com.betterrun.runepreview.recorder.StorageError
import com.betterrun.runepreview.recorder.StorageFailure
import org.json.JSONArray
import org.json.JSONObject
import java.util.TimeZone
import java.util.UUID
import kotlin.math.abs

internal fun json(vararg values: Pair<String, Any?>) = JSONObject().apply {
    values.forEach { (name, value) -> put(name, value) }
}

private val processEpoch = UUID.randomUUID().toString()

internal fun Mark.Companion.now() = Mark(
    System.currentTimeMillis() / 1000.0,
    SystemClock.elapsedRealtimeNanos() / 1_000_000_000.0,
    processEpoch,
)

internal fun Mark.encode() = json("utc" to utc, "uptime" to uptime, "epoch" to epoch)

private fun decodeMark(value: JSONObject) = Mark(
    value.getDouble("utc"), value.getDouble("uptime"), value.getString("epoch"),
)

internal fun recordingEvent(kind: String, at: Mark): Reading {
    val id = UUID.randomUUID().toString()
    return Reading("events", id, json("id" to id, "at" to at.encode(), "kind" to kind, "detail" to "").toString(), at)
}

internal data class Run(val body: JSONObject) {
    val id: String get() = body.getJSONObject("id").getString("value")
    val state: String get() = body.getString("state")
    val activeSeconds: Double get() = body.getDouble("activeSeconds")
    val startedAt: Double get() = body.getDouble("startedAt")
    val checkpoint: Mark get() = decodeMark(body.getJSONObject("checkpoint"))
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

    /** Ends the active stretch at [at], the last moment something was recorded. */
    fun interrupted(at: Mark, activeFrom: Mark? = null): Run {
        val next = next("interrupted", at, activeFrom)
        val intervals = next.body.getJSONArray("intervals")
        if (intervals.length() > 0) {
            val last = intervals.getJSONObject(intervals.length() - 1)
            if (!last.has("end")) last.put("end", at.utc)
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

/**
 * All writes are owned by the capture worker. Commit the evidence, checkpoint and run together.
 *
 * Android's own error handler deletes a damaged database. Here it's set aside, and [onDamaged] is told.
 */
internal class RecordingStore private constructor(
    context: Context, private val damaged: DamagedRecordings, private val errors: DatabaseErrorHandler,
) : SQLiteOpenHelper(context, FILE, null, 1, errors) {
    constructor(context: Context, damaged: DamagedRecordings, onDamaged: () -> Unit) :
        this(context, damaged, DatabaseErrorHandler { keep(it, damaged, onDamaged) })

    init { setWriteAheadLoggingEnabled(true) }

    val hasDamagedRecordings get() = damaged.exist()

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

    /** Newest first. A newer run that is finished doesn't hide an older one that isn't. */
    fun unfinished(): ReadRuns<Run> = storage(::getReadableDatabase) { db ->
        readRuns(db, "state NOT IN ('saved', 'discarded')") { id ->
            // Working out where it stopped reads every field that recovery needs.
            requireNotNull(run(db, id)).also { it.interrupted(it.checkpoint) }
        }
    }

    fun <T> saved(read: (JSONObject) -> T): ReadRuns<T> = storage(::getReadableDatabase) { db ->
        readRuns(db, "state = 'saved'") { id -> read(requireNotNull(inspect(db, id))) }
    }

    fun inspect(id: String): JSONObject? = storage(::getReadableDatabase) { db -> inspect(db, id) }

    fun commit(run: Run, readings: List<Reading>, checkpoint: Boolean) = storage(::getWritableDatabase) { db ->
        transaction(db) {
            val changes = ContentValues().apply {
                put("state", run.state)
                put("body", run.body.toString())
            }
            if (db.update("runs", changes, "id = ?", arrayOf(run.id)) == 0) {
                changes.put("id", run.id)
                db.insertOrThrow("runs", null, changes)
            }
            for (reading in readings) insertEvidence(db, run.id, reading.kind, reading.id, reading.body)
            if (checkpoint) {
                val body = json("at" to run.checkpoint.encode(), "state" to run.state, "activeSeconds" to run.activeSeconds)
                insertEvidence(db, run.id, "checkpoints", run.body.getInt("revision").toString(), body.toString())
            }
        }
    }

    private fun run(db: SQLiteDatabase, id: String): Run? =
        db.rawQuery("SELECT body FROM runs WHERE id = ?", arrayOf(id)).use {
            if (it.moveToFirst()) Run(JSONObject(it.getString(0))) else null
        }

    private fun inspect(db: SQLiteDatabase, id: String): JSONObject? {
        val result = json("run" to (run(db, id) ?: return null).body)
        for (kind in listOf("locations", "heartRates", "events", "checkpoints")) {
            val rows = JSONArray()
            db.rawQuery(
                "SELECT body FROM evidence WHERE run_id = ? AND kind = ? ORDER BY sequence", arrayOf(id, kind),
            ).use { while (it.moveToNext()) rows.put(JSONObject(it.getString(0))) }
            result.put(kind, rows)
        }
        return result
    }

    private fun <T> readRuns(db: SQLiteDatabase, condition: String, read: (String) -> T): ReadRuns<T> {
        val ids = db.rawQuery("SELECT id FROM runs WHERE $condition ORDER BY sequence DESC", null).use {
            buildList { while (it.moveToNext()) add(it.getString(0)) }
        }
        val runs = ids.mapNotNull { id ->
            try {
                read(id)
            } catch (error: SQLiteDatabaseCorruptException) {
                throw error
            } catch (_: Exception) {
                null // Whatever is wrong with this run, it's counted and the others are still read.
            }
        }
        return ReadRuns(runs, unreadable = ids.size - runs.size)
    }

    /** Runs one whole operation. If the database turns out to be damaged, it runs once more on the new one. */
    private fun <T> storage(open: () -> SQLiteDatabase, work: (SQLiteDatabase) -> T): T = try {
        try {
            attempt(open, work)
        } catch (_: SQLiteDatabaseCorruptException) {
            attempt(open, work)
        }
    } catch (error: SQLiteFullException) {
        throw StorageError(StorageFailure.FULL, error)
    } catch (error: SQLiteException) {
        throw StorageError(StorageFailure.UNAVAILABLE, error)
    }

    private fun <T> attempt(open: () -> SQLiteDatabase, work: (SQLiteDatabase) -> T): T {
        val db = open()
        try {
            return work(db)
        } catch (error: SQLiteDatabaseCorruptException) {
            // Android tells the handler about damage found by a statement, but not by BEGIN or COMMIT.
            if (db.isOpen) errors.onCorruption(db)
            throw error
        }
    }

    private fun transaction(db: SQLiteDatabase, work: () -> Unit) {
        db.beginTransaction()
        try {
            work()
            db.setTransactionSuccessful()
        } catch (error: Exception) {
            try {
                db.endTransaction()
            } catch (second: RuntimeException) {
                // SQLite rolls back by itself when storage is full, and then there's nothing left to end.
                error.addSuppressed(second)
            }
            throw error
        }
        db.endTransaction()
    }

    private fun insertEvidence(db: SQLiteDatabase, run: String, kind: String, id: String, body: String) {
        val values = ContentValues().apply {
            put("run_id", run)
            put("kind", kind)
            put("id", id)
            put("body", body)
        }
        db.insertWithOnConflict("evidence", null, values, SQLiteDatabase.CONFLICT_IGNORE)
    }

    companion object {
        const val FILE = "recordings.sqlite"

        /**
         * The files move before the database closes. SQLite leaves the files of a moved database alone when it
         * closes. Otherwise it would copy the -wal into the damaged file and delete it.
         */
        private fun keep(db: SQLiteDatabase, damaged: DamagedRecordings, onDamaged: () -> Unit) {
            val kept = damaged.setAside() != null
            if (db.isOpen) {
                try {
                    if (db.inTransaction()) db.endTransaction()
                } catch (_: SQLiteException) {
                    // A damaged database may not roll back. Nothing more is written to it either way.
                }
                db.close()
            }
            if (kept) onDamaged()
        }
    }
}
