package com.betterrun.runepreview.recorder

/** One stretch of active recording, in UTC seconds. [seconds] comes from the monotonic clock. */
internal data class ActiveInterval(val start: Double, val end: Double, val seconds: Double, val clockAmbiguous: Boolean)

/** Where a moment falls in a run: which stretch, and how much active time had passed. */
internal data class ActiveMoment(val interval: Int, val seconds: Double)

internal class ActiveTime(private val intervals: List<ActiveInterval>) {
    /** Null during a pause or interruption, and where a clock change makes it impossible to tell. */
    fun at(utc: Double): ActiveMoment? {
        val index = intervals.indices.singleOrNull { utc in intervals[it].start..intervals[it].end } ?: return null
        val interval = intervals[index]
        if (interval.clockAmbiguous) return null
        val before = intervals.take(index).sumOf { it.seconds }
        val span = interval.end - interval.start
        if (span <= 0) return ActiveMoment(index, before)
        return ActiveMoment(index, before + (utc - interval.start) / span * interval.seconds)
    }
}
