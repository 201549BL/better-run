package com.betterrun.runepreview.recorder

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** One active stretch of a run on the wall clock, and the active time that had passed before it. */
internal class ActiveWindow(val start: Double, val end: Double, val before: Double, val seconds: Double, val isAmbiguous: Boolean) {
    fun activeTime(utc: Double) = before + (utc - start) / (end - start) * seconds
    fun contains(utc: Double) = utc >= min(start, end) && utc <= max(start, end)
}

/** The part of a window that no other window overlaps. */
internal class ActivePiece(val window: ActiveWindow, val start: Double, val end: Double)

/** Tells how much active time had passed at a moment, where the clocks make that possible. */
internal class ActiveTimeline(run: RunRecord) {
    val activeSeconds: Double? = run.activeSeconds.takeIf { it >= 0 }

    /** False when the run's own times contradict each other. Then nothing is worked out from them. */
    val isConsistent: Boolean
    private val windows: List<ActiveWindow>
    private val pieces: List<ActivePiece>

    init {
        var consistent = activeSeconds != null
        var before = 0.0
        windows = run.intervals.map {
            val end = it.end ?: run.checkpoint.utc
            val seconds = it.seconds.coerceAtLeast(0.0)
            val isImpossible = it.seconds < 0 || (!it.clockAmbiguous && (end < it.start || (end == it.start && seconds > 0)))
            if (isImpossible) consistent = false
            ActiveWindow(it.start, end, before, seconds, it.clockAmbiguous || isImpossible).also { before += seconds }
        }
        isConsistent = consistent && abs(before - (activeSeconds ?: 0.0)) <= ROUNDING_TOLERANCE
        pieces = windows.filter { !it.isAmbiguous && it.seconds > 0 && it.end > it.start }.flatMap(::piecesOf)
    }

    /** Null during a pause or an interruption, and where a clock change makes it impossible to tell. */
    fun piece(utc: Double): ActivePiece? {
        val window = windows.singleOrNull { it.contains(utc) } ?: return null
        return pieces.firstOrNull { it.window === window && utc >= it.start && utc <= it.end }
    }

    private fun piecesOf(window: ActiveWindow): List<ActivePiece> {
        var ranges = listOf(window.start to window.end)
        for (other in windows) {
            if (other === window) continue
            val lower = min(other.start, other.end)
            val upper = max(other.start, other.end)
            ranges = ranges.flatMap { (start, end) ->
                if (lower >= end || upper <= start) listOf(start to end)
                else listOf(start to lower, upper to end).filter { it.second > it.first }
            }
        }
        return ranges.map { (start, end) -> ActivePiece(window, start, end) }
    }
}

/**
 * Which run of the app the wall clock belonged to at each moment, from every mark in a recording.
 *
 * If the clock was changed, one moment can belong to two of them, or to none. Then what arrived isn't used.
 */
internal class ClockTimeline(recording: Recording) {
    private class Period(val start: Double, val end: Double, val epoch: String?)

    private val changed: Set<String>
    private val periods: List<Period>

    init {
        val belt = recording.run.heartRate as? HeartRateChoice.Belt
        val marks = (
            listOf(recording.run.checkpoint) + recording.checkpoints.map { it.at } + recording.events.map { it.delivered } +
                recording.locations.map { it.delivered } +
                recording.heartRates.filter { it.source.id == belt?.source?.id }.map { it.delivered }
            ).filter { it.uptime >= 0 }
        changed = marks.groupBy { it.epoch }.filterValues { sameEpoch ->
            val offsets = sameEpoch.map { it.utc - it.uptime }
            offsets.max() - offsets.min() > CLOCK_TOLERANCE_SECONDS
        }.keys
        val starts = mutableListOf<Pair<Double, String?>>()
        for ((utc, together) in marks.groupBy { it.utc }.toSortedMap()) {
            val epoch = together.map { it.epoch }.distinct().singleOrNull()
            if (starts.isEmpty() || starts.last().second != epoch) starts.add(utc to epoch)
        }
        periods = starts.mapIndexed { index, (utc, epoch) ->
            Period(utc, starts.getOrNull(index + 1)?.first ?: Double.POSITIVE_INFINITY, epoch)
        }
    }

    /** When the period that [mark] belongs to ends, or null if its time can't be trusted. */
    fun validUntil(mark: Mark): Double? {
        if (mark.uptime < 0 || mark.epoch in changed) return null
        val period = periods.getOrNull(countUntil(periods) { it.start <= mark.utc } - 1)
        return period?.takeIf { it.epoch == mark.epoch }?.end
    }

    /** Whether nothing came between the two. */
    fun agree(first: Mark, second: Mark): Boolean {
        val firstEnd = validUntil(first) ?: return false
        val secondEnd = validUntil(second) ?: return false
        return firstEnd > second.utc && secondEnd > first.utc
    }
}

/** How many items at the start of a sorted list match. */
internal fun <T> countUntil(sorted: List<T>, matches: (T) -> Boolean): Int {
    var lower = 0
    var upper = sorted.size
    while (lower < upper) {
        val middle = (lower + upper) / 2
        if (matches(sorted[middle])) lower = middle + 1 else upper = middle
    }
    return lower
}
