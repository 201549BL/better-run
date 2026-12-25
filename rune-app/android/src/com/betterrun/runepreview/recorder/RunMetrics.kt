package com.betterrun.runepreview.recorder

import kotlin.math.max
import kotlin.math.min

/** A kilometre, or the part of one that a run ended with. [start] and [end] are seconds of active time. */
internal data class Split(val number: Int, val metres: Double, val start: Double, val end: Double) {
    val isWhole get() = metres == KILOMETRE
    val activeSeconds get() = end - start
}

/** When the runner was moving, as far as GPS can tell. Ranges are seconds of active time. */
internal data class Movement(val ranges: List<ClosedFloatingPointRange<Double>>, val coveredSeconds: Double) {
    fun movingSeconds(from: Double, to: Double) =
        ranges.sumOf { max(0.0, min(to, it.endInclusive) - max(from, it.start)) }

    val stoppedSeconds get() = max(0.0, coveredSeconds - ranges.sumOf { it.endInclusive - it.start })
}

/**
 * What a recording says about its run. `RunMetricsCalculator.swift` and `ActivityRecord.swift` work it out the
 * same way, and both are tested with the recordings in `ios/Recorder/Tests/Fixtures`.
 */
internal class RunMetrics(recording: Recording) {
    private val run = recording.run
    private val timeline = ActiveTimeline(run)
    private val clocks = ClockTimeline(recording)

    val path = distancePath(recording.locations, timeline, clocks)
    val metres get() = path.metres
    val heartRate = heartRateSummary(recording, timeline, clocks)

    /** Null when it isn't known. */
    val activeSeconds get() = timeline.activeSeconds
    val elapsedSeconds = max(0.0, (run.endedAt ?: run.checkpoint.utc) - run.startedAt)

    /** Empty when no distance is known. */
    val splits: List<Split> = activeSeconds?.takeIf { timeline.isConsistent }?.let { splits(path, it) }.orEmpty()

    /** Null until the runner has finished, and when GPS says nothing about it. */
    private val movement = if (timeline.isConsistent && (run.state == RunState.REVIEWING || run.state == RunState.SAVED)) {
        movement(path.edges)
    } else null
    val stoppedSeconds get() = movement?.stoppedSeconds

    /** Time without GPS counts as moving, because nothing shows that the runner stood still. */
    val movingSeconds get() = activeSeconds?.let { min(elapsedSeconds, it - (stoppedSeconds ?: 0.0)) }

    fun movingSeconds(split: Split): Double {
        val moving = movement?.movingSeconds(split.start, split.end) ?: return split.activeSeconds
        val located = path.edges.sumOf { max(0.0, min(split.end, it.end) - max(split.start, it.start)) }
        return split.activeSeconds - max(0.0, min(split.activeSeconds, located) - moving)
    }
}

private fun splits(path: DistancePath, activeSeconds: Double): List<Split> {
    val progress = RunProgress(path)
    var start = 0.0
    val whole = progress.kilometres.map { kilometre ->
        val end = min(activeSeconds, start + kilometre.seconds)
        Split(kilometre.number, KILOMETRE, start, end).also { start = end }
    }
    if (progress.metresInKilometre <= ROUNDING_TOLERANCE) return whole
    return whole + Split(whole.size + 1, progress.metresInKilometre, start, activeSeconds)
}

/** Looks at five seconds at a time, because one step alone is too uncertain. */
private fun movement(edges: List<DistanceEdge>): Movement? {
    val ranges = mutableListOf<ClosedFloatingPointRange<Double>>()
    var covered = 0.0
    val window = mutableListOf<DistanceEdge>()
    fun finishWindow() {
        if (window.isEmpty()) return
        val seconds = window.sumOf { it.end - it.start }
        val metres = window.sumOf { (it.end - it.start) * (it.speed ?: (it.metres / (it.end - it.start))) }
        covered += seconds
        if (metres / seconds >= MIN_MOVING_METRES_PER_SECOND) {
            val start = window.first().start
            val connected = ranges.lastOrNull()?.takeIf { it.endInclusive == start }?.also { ranges.removeAt(ranges.lastIndex) }
            ranges.add((connected?.start ?: start)..window.last().end)
        }
        window.clear()
    }
    for (edge in edges) {
        if (edge.end <= edge.start) continue
        val previous = window.lastOrNull()
        if (previous != null && (previous.stretch != edge.stretch || previous.end != edge.start)) finishWindow()
        window.add(edge)
        if (window.sumOf { it.end - it.start } >= MOVEMENT_WINDOW_SECONDS) finishWindow()
    }
    finishWindow()
    return if (covered > 0) Movement(ranges, covered) else null
}

private const val MOVEMENT_WINDOW_SECONDS = 5.0
private const val MIN_MOVING_METRES_PER_SECOND = 0.9
