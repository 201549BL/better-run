package com.betterrun.runepreview.recorder

import kotlin.math.abs

/** Each [tag] is saved with a run, so it never changes. */
internal enum class RunState(val tag: String) {
    RECORDING("recording"),
    PAUSED("paused"),
    INTERRUPTED("interrupted"),
    REVIEWING("reviewing"),
    SAVED("saved"),
    DISCARDED("discarded");

    /** The sensors stay on during a pause. */
    val isCapturing get() = this == RECORDING || this == PAUSED
    val isFinished get() = this == SAVED || this == DISCARDED
}

/** One stretch of active recording. [seconds] comes from the monotonic clock. [end] is null while it's still going. */
internal data class ActiveInterval(val start: Double, val end: Double?, val seconds: Double, val clockAmbiguous: Boolean)

/** Where readings come from. */
internal data class CaptureSource(val id: String, val name: String, val device: String?)

internal sealed interface HeartRateChoice {
    data object GpsOnly : HeartRateChoice
    data class Belt(val source: CaptureSource) : HeartRateChoice
}

/** What is known about a run, apart from its readings. Moments are UTC seconds. */
internal data class RunRecord(
    val id: String,
    /** A new one each time the sensors start, so readings from an earlier start can be told apart. */
    val generation: String,
    val state: RunState,
    val startedAt: Double,
    val endedAt: Double?,
    val localOffsetSeconds: Int,
    val appVersion: String,
    val formatVersion: Int,
    val heartRate: HeartRateChoice,
    val activeSeconds: Double,
    val intervals: List<ActiveInterval>,
    /** The last moment this run is known to have reached. */
    val checkpoint: Mark,
    val revision: Int,
) {
    // Each change gives the run as it is afterwards, or null if its state doesn't allow the change.
    // `activeFrom` is when the runner last started or resumed. It's null if they aren't running, or if the app
    // has restarted since.

    fun paused(at: Mark, activeFrom: Mark?): RunRecord? =
        if (state == RunState.RECORDING) next(RunState.PAUSED, at, stretchesTo(at, activeFrom, ends = true)) else null

    /** Active time starts again at [at]. Nothing in between counts. */
    fun resumed(at: Mark, generation: String): RunRecord? = when (state) {
        RunState.PAUSED, RunState.INTERRUPTED, RunState.REVIEWING ->
            next(RunState.RECORDING, at, intervals + ActiveInterval(at.utc, null, 0.0, false)).copy(generation = generation)
        RunState.RECORDING, RunState.SAVED, RunState.DISCARDED -> null
    }

    /** The recording stopped by itself. [at] is the last moment that something was recorded. */
    fun interrupted(at: Mark, activeFrom: Mark?): RunRecord? =
        if (state.isCapturing) next(RunState.INTERRUPTED, at, stretchesTo(at, activeFrom, ends = true)) else null

    fun reviewed(at: Mark, activeFrom: Mark?): RunRecord? = when (state) {
        RunState.RECORDING, RunState.PAUSED -> next(RunState.REVIEWING, at, stretchesTo(at, activeFrom, ends = true))
        RunState.INTERRUPTED -> next(RunState.REVIEWING, checkpoint, intervals)
        RunState.REVIEWING, RunState.SAVED, RunState.DISCARDED -> null
    }

    fun saved(): RunRecord? = if (state == RunState.REVIEWING) next(RunState.SAVED, checkpoint, intervals) else null

    fun discarded(): RunRecord? = when (state) {
        RunState.INTERRUPTED, RunState.REVIEWING -> next(RunState.DISCARDED, checkpoint, intervals)
        RunState.RECORDING, RunState.PAUSED, RunState.SAVED, RunState.DISCARDED -> null
    }

    /** The same run, now known to have reached [at]. */
    fun reached(at: Mark, activeFrom: Mark?): RunRecord = next(state, at, stretchesTo(at, activeFrom, ends = false))

    private fun next(state: RunState, at: Mark, intervals: List<ActiveInterval>) = copy(
        state = state,
        endedAt = if (state.isCapturing) null else endedAt ?: at.utc,
        activeSeconds = intervals.sumOf { it.seconds },
        intervals = intervals,
        checkpoint = at,
        revision = revision + 1,
    )

    /** Only the last stretch can still be going. */
    private fun stretchesTo(at: Mark, activeFrom: Mark?, ends: Boolean): List<ActiveInterval> {
        val last = intervals.lastOrNull()?.takeIf { it.end == null } ?: return intervals
        val end = if (ends) at.utc else null
        if (activeFrom == null) return intervals.dropLast(1) + last.copy(end = end)
        val sameClock = at.epoch == activeFrom.epoch
        val seconds = if (sameClock) (at.uptime - activeFrom.uptime).coerceAtLeast(0.0) else 0.0
        val ambiguous = !sameClock || abs(at.utc - activeFrom.utc - seconds) > CLOCK_TOLERANCE_SECONDS
        return intervals.dropLast(1) + ActiveInterval(last.start, end, seconds, ambiguous)
    }

    companion object {
        fun started(id: String, generation: String, at: Mark, localOffsetSeconds: Int, heartRate: HeartRateChoice) = RunRecord(
            id, generation, RunState.RECORDING, startedAt = at.utc, endedAt = null, localOffsetSeconds, "rune-android-preview",
            formatVersion = 2, heartRate, activeSeconds = 0.0, listOf(ActiveInterval(at.utc, null, 0.0, false)), at, revision = 1,
        )
    }
}

/** How far the wall clock may drift from the monotonic one before its times can't be trusted. */
internal const val CLOCK_TOLERANCE_SECONDS = 2.0
