package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.json.JsonError
import java.util.UUID

/**
 * Records one run at a time, from what the phone's sensors report and what the runner asks for.
 *
 * A change that the run's state doesn't allow does nothing. The button for it is already gone, so the tap came
 * late. A change that throws a [StorageError] hasn't happened, and the readings stay for the next write.
 */
internal class Recorder(
    private val store: RunStore,
    private val clock: Clock,
    private val newId: () -> String = { UUID.randomUUID().toString() },
) {
    /** The run being recorded or reviewed, or the last one that was finished. */
    var run: RunRecord? = null
        private set

    /** Null when the saved readings couldn't be read, because then the distance so far is unknown. */
    var progress: RunProgress? = null
        private set

    /** False until the app has looked for a run that was never finished. A new run can't start before that. */
    var hasRecovered = false
        private set

    /** Why the last write failed. Null as soon as one works. */
    private var storageFailure: StorageFailure? = null
    private val held = HeldReadings()
    private var activeFrom: Mark? = null
    private var captureFrom: Mark? = null
    private var lastCheckpoint: Mark? = null

    val isCapturing get() = run?.state?.isCapturing == true
    val hasUnfinishedRun get() = run?.state?.isFinished == false

    /** Whether to keep the sensors on for the run. When too much is held, there is no room for more. */
    val isListening get() = isCapturing && !held.isFull
    val canRetrySaving get() = storageFailure != null && !held.isEmpty

    /** The belt this run is recorded with. */
    val belt get() = (run?.heartRate as? HeartRateChoice.Belt)?.source
    val activeSeconds get() = activeSecondsAt(clock.now().uptime)

    /** What the runner should know about storage right now, whatever they last did. */
    val storageNotice: String? get() = storageFailure?.let {
        storageNotice(it, when {
            run?.state == RunState.PAUSED -> Capture.PAUSED
            isCapturing && held.isFull -> Capture.STOPPED
            isCapturing -> Capture.RUNNING
            held.hasObservations -> Capture.ENDED
            else -> Capture.IDLE
        })
    } ?: "Better Run can’t open the runs on this phone yet. It keeps trying. If storage is full, free some space.".takeUnless { hasRecovered }

    // ── What the runner asks for ──

    /** Looks for an unfinished run first, if that hasn't worked yet. A run that it finds is shown instead. */
    fun start(heartRate: HeartRateChoice, localOffsetSeconds: Int) {
        if (!hasRecovered) findUnfinished()
        if (hasUnfinishedRun) return
        val now = clock.now()
        commit(RunRecord.started(newId(), newId(), now, localOffsetSeconds, heartRate), EventKind.RECORDING)
        progress = RunProgress()
        captureFrom = now
        activeFrom = now
    }

    fun pause() {
        commit(run?.paused(clock.now(), activeFrom) ?: return, EventKind.PAUSE)
        activeFrom = null
    }

    /** Continues a paused run, or one that had stopped. */
    fun resume() {
        val current = run ?: return
        val now = clock.now()
        val sensorsStayedOn = current.state == RunState.PAUSED
        commit(current.resumed(now, if (sensorsStayedOn) current.generation else newId()) ?: return, EventKind.RESUME)
        if (!sensorsStayedOn) captureFrom = now
        activeFrom = now
        progress?.endStretch()
        if (progress == null) progress = savedProgress(current.id)
    }

    fun review() {
        commit(run?.reviewed(clock.now(), activeFrom) ?: return, EventKind.REVIEWING)
        stopCapture()
    }

    fun save() {
        commit(run?.saved() ?: return, EventKind.SAVED)
        recover()
    }

    fun discard() {
        commit(run?.discarded() ?: return, EventKind.DISCARDED)
        recover()
    }

    fun retrySaving() {
        if (run != null) saveHeld(captureMark())
    }

    // ── What the phone reports ──

    /** [measuredAt] is the fix's own time on the monotonic clock. */
    fun add(fix: GpsFix, measuredAt: Double) {
        val current = run ?: return
        val from = captureFrom ?: return
        if (measuredAt < from.uptime || fix.observedAt < current.startedAt) return
        val isActive = activeFrom?.let { measuredAt >= it.uptime } == true
        if (isActive) progress?.add(fix, activeSecondsAt(measuredAt))
        accept(fix)
    }

    fun add(packet: HeartRatePacket) {
        if (isCapturing && packet.source.id == belt?.id) accept(packet)
    }

    /** Comes about once a second, so a failed write is tried again without anyone asking. */
    fun tick() {
        if (!hasRecovered) recover()
        if (run == null || (!isCapturing && held.isEmpty)) return
        val at = captureMark()
        if (!held.isEmpty || isCheckpointDue(at)) saveHeld(at)
    }

    /** The sensors were stopped, and the runner didn't ask for it. */
    fun captureLost() {
        if (isCapturing) interrupt(held.lastDelivered ?: run?.checkpoint ?: return)
    }

    /**
     * The store has started over with a new database. The runs in the old one can't be listed any more, but an
     * unfinished run is written to the new one. Otherwise it could be neither reviewed nor discarded.
     */
    fun storeStartedOver() {
        if (hasUnfinishedRun) saveHeld(captureMark(), checkpoint = true)
    }

    /** Opens a run that was never finished, whatever was recorded after it. */
    fun recover() {
        try {
            findUnfinished()
        } catch (_: StorageError) {
            // The notice says so, and the next tick tries again.
        }
    }

    private fun findUnfinished() {
        hasRecovered = false
        val found = store.unfinished().runs.firstOrNull()
        hasRecovered = true
        if (found == null) return
        run = found
        progress = savedProgress(found.id)
        if (isCapturing) interrupt(found.checkpoint)
    }

    /** The run can be resumed and saved without this. Until it's known, its distance is shown as unavailable. */
    private fun savedProgress(id: String): RunProgress? = try {
        store.recording(id)?.let { RunProgress(RunMetrics(it).path) }
    } catch (_: StorageError) {
        null
    } catch (_: JsonError) {
        null
    }

    /**
     * The interruption has already happened, so it shows even if it can't be saved yet. If the app stops before
     * that, the next launch finds the run at its last checkpoint and gets here again.
     */
    private fun interrupt(at: Mark) {
        run = run?.interrupted(at, activeFrom) ?: return
        stopCapture()
        held.hold(event(EventKind.INTERRUPTED, clock.now()))
        saveHeld(at, checkpoint = true)
    }

    private fun stopCapture() {
        activeFrom = null
        captureFrom = null
    }

    /** The reading is held before anything is written, so a failed write can't lose it. */
    private fun accept(reading: Reading) {
        held.hold(reading)
        saveHeld(reading.delivered)
        if (held.isFull) held.hold(event(EventKind.CAPTURE_STOPPED, reading.delivered))
    }

    private fun saveHeld(at: Mark, checkpoint: Boolean = isCheckpointDue(at)) {
        try {
            commit(run?.reached(at, activeFrom) ?: return, event = null, checkpoint)
        } catch (_: StorageError) {
            // The notice says so, and what is held goes into the next write.
        }
    }

    /**
     * Everything held goes into the same write as [next], so no state or checkpoint is ever saved ahead of a
     * reading that came before it. If the write fails, the run stays as it was and the readings stay held.
     */
    private fun commit(next: RunRecord, event: EventKind?, checkpoint: Boolean = true) {
        val last = listOfNotNull(event?.let { event(it, clock.now()) })
        try {
            held.save { readings -> store.commit(next, readings + last, checkpoint) }
        } catch (error: StorageError) {
            storageFailure = error.failure
            throw error
        }
        storageFailure = null
        run = next
        if (checkpoint) lastCheckpoint = next.checkpoint
    }

    private fun event(kind: EventKind, at: Mark) = RecordingEvent(newId(), at, kind)

    /** A run that has stopped ends at its checkpoint, whenever it's saved. */
    private fun captureMark(): Mark {
        val now = clock.now()
        return if (isCapturing) now else run?.checkpoint ?: now
    }

    private fun isCheckpointDue(at: Mark): Boolean {
        val checkpoint = lastCheckpoint ?: return true
        return checkpoint.epoch != at.epoch || at.uptime - checkpoint.uptime >= CHECKPOINT_SECONDS
    }

    private fun activeSecondsAt(uptime: Double): Double {
        val current = run ?: return 0.0
        val from = activeFrom ?: return current.activeSeconds
        return current.intervals.dropLast(1).sumOf { it.seconds } + (uptime - from.uptime).coerceAtLeast(0.0)
    }

    private companion object {
        const val CHECKPOINT_SECONDS = 2.0
    }
}
