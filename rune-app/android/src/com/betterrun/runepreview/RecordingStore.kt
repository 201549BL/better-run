package com.betterrun.runepreview

import android.content.ContentValues
import android.content.Context
import android.database.DatabaseErrorHandler
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteDatabaseCorruptException
import android.database.sqlite.SQLiteException
import android.database.sqlite.SQLiteFullException
import android.database.sqlite.SQLiteOpenHelper
import com.betterrun.runepreview.json.JsonError
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.parseJson
import com.betterrun.runepreview.recorder.Checkpoint
import com.betterrun.runepreview.recorder.DamagedRecordings
import com.betterrun.runepreview.recorder.GpsFix
import com.betterrun.runepreview.recorder.HeartRatePacket
import com.betterrun.runepreview.recorder.ReadRuns
import com.betterrun.runepreview.recorder.Reading
import com.betterrun.runepreview.recorder.Recording
import com.betterrun.runepreview.recorder.RecordingCodec
import com.betterrun.runepreview.recorder.RecordingEvent
import com.betterrun.runepreview.recorder.RunRecord
import com.betterrun.runepreview.recorder.RunState
import com.betterrun.runepreview.recorder.RunStore
import com.betterrun.runepreview.recorder.StorageError
import com.betterrun.runepreview.recorder.StorageFailure

/**
 * All writes are owned by the capture worker. Commit the evidence, checkpoint and run together.
 *
 * Android's own error handler deletes a damaged database. Here it's set aside, and [onDamaged] is told.
 */
internal class RecordingStore private constructor(
    context: Context, private val damaged: DamagedRecordings, private val errors: DatabaseErrorHandler,
) : SQLiteOpenHelper(context, FILE, null, 1, errors), RunStore {
    constructor(context: Context, damaged: DamagedRecordings, onDamaged: () -> Unit) :
        this(context, damaged, DatabaseErrorHandler { keep(it, damaged, onDamaged) })

    init { setWriteAheadLoggingEnabled(true) }

    override val hasDamagedRecordings get() = damaged.exist()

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

    override fun unfinished(): ReadRuns<RunRecord> = storage(::getReadableDatabase) { db ->
        readRuns(db, "state NOT IN (?, ?)", RunState.SAVED, RunState.DISCARDED) { it }
    }

    override fun <T> saved(read: (Recording) -> T): ReadRuns<T> = storage(::getReadableDatabase) { db ->
        readRuns(db, "state = ?", RunState.SAVED) { read(recording(db, it)) }
    }

    override fun recording(id: String): Recording? = storage(::getReadableDatabase) { db ->
        bodies(db, "SELECT body FROM runs WHERE id = ?", id).firstOrNull()?.let { recording(db, RecordingCodec.run(parse(it))) }
    }

    override fun commit(run: RunRecord, readings: List<Reading>, checkpoint: Boolean) = storage(::getWritableDatabase) { db ->
        transaction(db) {
            val changes = ContentValues().apply {
                put("state", run.state.tag)
                put("body", RecordingCodec.encode(run).encode())
            }
            if (db.update("runs", changes, "id = ?", arrayOf(run.id)) == 0) {
                changes.put("id", run.id)
                db.insertOrThrow("runs", null, changes)
            }
            for (reading in readings) {
                val kind = when (reading) {
                    is GpsFix -> RecordingCodec.LOCATIONS
                    is HeartRatePacket -> RecordingCodec.HEART_RATES
                    is RecordingEvent -> RecordingCodec.EVENTS
                }
                insertEvidence(db, run.id, kind, reading.id, RecordingCodec.encode(reading))
            }
            if (checkpoint) {
                val body = RecordingCodec.encode(Checkpoint(run.checkpoint, run.state, run.activeSeconds))
                insertEvidence(db, run.id, RecordingCodec.CHECKPOINTS, run.revision.toString(), body)
            }
        }
    }

    private fun recording(db: SQLiteDatabase, run: RunRecord): Recording {
        fun <T> evidence(kind: String, read: (JsonObject) -> T): List<T> =
            bodies(db, "SELECT body FROM evidence WHERE run_id = ? AND kind = ? ORDER BY sequence", run.id, kind).map { read(parse(it)) }
        return Recording(
            run, evidence(RecordingCodec.LOCATIONS, RecordingCodec::location), evidence(RecordingCodec.HEART_RATES, RecordingCodec::heartRate),
            evidence(RecordingCodec.EVENTS, RecordingCodec::event), evidence(RecordingCodec.CHECKPOINTS, RecordingCodec::checkpoint),
        )
    }

    /** A run that this version can't read is counted, and the others are still read. */
    private fun <T> readRuns(db: SQLiteDatabase, condition: String, vararg states: RunState, read: (RunRecord) -> T): ReadRuns<T> {
        val tags = states.map { it.tag }.toTypedArray()
        val bodies = bodies(db, "SELECT body FROM runs WHERE $condition ORDER BY sequence DESC", *tags)
        val runs = bodies.mapNotNull {
            try {
                read(RecordingCodec.run(parse(it)))
            } catch (_: JsonError) {
                null
            }
        }
        return ReadRuns(runs, unreadable = bodies.size - runs.size)
    }

    private fun bodies(db: SQLiteDatabase, query: String, vararg arguments: String): List<String> =
        db.rawQuery(query, arguments).use { rows -> buildList { while (rows.moveToNext()) add(rows.getString(0)) } }

    private fun parse(body: String) = parseJson(body) as? JsonObject ?: throw JsonError("should be an object")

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

    private fun insertEvidence(db: SQLiteDatabase, run: String, kind: String, id: String, body: JsonObject) {
        val values = ContentValues().apply {
            put("run_id", run)
            put("kind", kind)
            put("id", id)
            put("body", body.encode())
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
