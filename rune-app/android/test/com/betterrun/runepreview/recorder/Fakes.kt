package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.json.JsonArray
import com.betterrun.runepreview.json.JsonError
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.nested
import com.betterrun.runepreview.json.objects
import com.betterrun.runepreview.json.parseJson
import java.io.File

/** Starts at a whole second, so that times in tests are easy to read. */
internal class TestClock(var seconds: Double = 0.0, var epoch: String = "first launch") : Clock {
    override fun now() = Mark(START + seconds, 100 + seconds, epoch)

    companion object {
        const val START = 1_800_000_000.0
    }
}

/** Keeps what a phone's database would, as the same text. It can refuse, like a full phone. */
internal class MemoryStore : RunStore {
    /** The database has a run's state twice: in a column to search by, and in the body. */
    private data class Row(val state: RunState, val body: String)

    private val runs = linkedMapOf<String, Row>()
    private val evidence = mutableMapOf<String, MutableList<Reading>>()
    private val checkpoints = mutableMapOf<String, MutableList<Checkpoint>>()
    var refuses: StorageFailure? = null
    override var hasDamagedRecordings = false

    /** Changes the text of a stored run, as damage or another version of the app could. */
    fun rewrite(id: String, change: (String) -> String) = runs.set(id, runs.getValue(id).let { it.copy(body = change(it.body)) })

    fun startOver() {
        runs.clear(); evidence.clear(); checkpoints.clear()
        hasDamagedRecordings = true
    }

    fun states() = runs.keys.map { recording(it)?.run?.state }
    fun events(id: String) = recording(id)?.events.orEmpty().map { it.kind }

    override fun unfinished() = decoded { !it.isFinished }
    override fun <T> saved(read: (Recording) -> T): ReadRuns<T> {
        val saved = decoded { it == RunState.SAVED }
        return ReadRuns(saved.runs.map { read(recordingOf(it)) }, saved.unreadable)
    }

    private fun decoded(matches: (RunState) -> Boolean): ReadRuns<RunRecord> {
        answer()
        val rows = runs.values.reversed().filter { matches(it.state) }
        val found = rows.mapNotNull {
            try {
                decoded(it.body)
            } catch (_: JsonError) {
                null
            }
        }
        return ReadRuns(found, unreadable = rows.size - found.size)
    }

    override fun recording(id: String): Recording? {
        answer()
        return runs[id]?.let { recordingOf(decoded(it.body)) }
    }

    override fun commit(run: RunRecord, readings: List<Reading>, checkpoint: Boolean) {
        answer()
        runs[run.id] = Row(run.state, RecordingCodec.encode(run).encode())
        evidence.getOrPut(run.id, ::mutableListOf) += readings
        if (checkpoint) checkpoints.getOrPut(run.id, ::mutableListOf) += Checkpoint(run.checkpoint, run.state, run.activeSeconds)
    }

    private fun decoded(body: String) = RecordingCodec.run(parseJson(body) as JsonObject)
    private fun recordingOf(run: RunRecord): Recording {
        val readings = evidence[run.id].orEmpty()
        return Recording(
            run, readings.filterIsInstance<GpsFix>(), readings.filterIsInstance<HeartRatePacket>(),
            readings.filterIsInstance<RecordingEvent>(), checkpoints[run.id].orEmpty(),
        )
    }

    private fun answer() {
        refuses?.let { throw StorageError(it, Exception()) }
    }
}

/** The recordings that the iPhone's tests use too, and what the iPhone works out from them. */
internal object Fixtures {
    private val folder = File("../ios/Recorder/Tests/Fixtures")
    val index get() = (parseJson(File(folder, "index.json").readText()) as JsonArray)
        .items.map { it as JsonObject }

    fun json(name: String) = parseJson(File(folder, name).readText()) as JsonObject
    fun recording(name: String) = recording(json(name))

    fun recording(json: JsonObject) = Recording(
        json.nested("run", RecordingCodec::run), json.objects(RecordingCodec.LOCATIONS, RecordingCodec::location),
        json.objects(RecordingCodec.HEART_RATES, RecordingCodec::heartRate), json.objects(RecordingCodec.EVENTS, RecordingCodec::event),
        json.objects(RecordingCodec.CHECKPOINTS, RecordingCodec::checkpoint),
    )
}
