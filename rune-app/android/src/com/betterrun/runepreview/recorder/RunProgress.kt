package com.betterrun.runepreview.recorder

/** A GPS fix. [at] is when it was measured, in UTC seconds. */
internal data class Fix(val latitude: Double, val longitude: Double, val accuracy: Double, val at: Double)

internal data class Kilometre(val number: Int, val seconds: Double)

/**
 * The distance, kilometres and route of a run, built one fix at a time.
 *
 * A live run and a saved one use the same rules. After a crash, adding the saved fixes again gives back what
 * the screen showed, so the run continues from there.
 */
internal class RunProgress(private val metresBetween: (Fix, Fix) -> Double) {
    private var last: Fix? = null
    private var lastActiveSeconds = 0.0
    private val segments = mutableListOf<MutableList<Fix>>()
    private val completed = mutableListOf<Kilometre>()

    /** Null until two fixes connect. Having no evidence of distance isn't the same as zero. */
    var metres: Double? = null
        private set

    /** Active time when the current kilometre began. */
    var kilometreStarted = 0.0
        private set
    val kilometres: List<Kilometre> get() = completed
    val metresInKilometre get() = (metres ?: 0.0) - completed.size * KILOMETRE

    /** Unbroken stretches of the route. A stretch needs two fixes. */
    val route: List<List<Fix>> get() = segments.filter { it.size > 1 }

    /** Adds a fix that was measured while the run was active, after [activeSeconds] of active time. */
    fun add(fix: Fix, activeSeconds: Double) {
        val previous = last
        val previousActiveSeconds = lastActiveSeconds
        last = fix.takeIf { it.accuracy in 0.0..MAX_ACCURACY_METRES }
        lastActiveSeconds = activeSeconds
        if (last == null) return
        val step = previous?.let { step(it, fix) }
        if (previous == null || step == null) {
            segments.add(mutableListOf(fix))
            return
        }
        segments.last().add(fix)
        val before = metres ?: 0.0
        val after = before + step
        metres = after
        val boundary = (completed.size + 1) * KILOMETRE
        if (after < boundary) return
        val crossed = previousActiveSeconds + (boundary - before) / step * (activeSeconds - previousActiveSeconds)
        completed.add(Kilometre(completed.size + 1, crossed - kilometreStarted))
        kilometreStarted = crossed
    }

    /** Adds saved fixes. Those from a pause or an interruption are left out, and nothing connects across one. */
    fun addSaved(fixes: List<Fix>, active: ActiveTime) {
        var interval: Int? = null
        for (fix in fixes.sortedBy { it.at }) {
            val moment = active.at(fix.at)
            if (moment?.interval != interval) endStretch()
            interval = moment?.interval
            if (moment != null) add(fix, moment.seconds)
        }
    }

    /** The next fix starts a new stretch, so a pause or an interruption is never bridged. */
    fun endStretch() {
        last = null
    }

    /** Null when the time or the speed between two fixes suggests a gap or a GPS jump. */
    private fun step(from: Fix, to: Fix): Double? {
        val seconds = to.at - from.at
        if (seconds <= 0 || seconds > MAX_GAP_SECONDS) return null
        return metresBetween(from, to).takeIf { it.isFinite() && it <= seconds * MAX_METRES_PER_SECOND }
    }

    private companion object {
        const val KILOMETRE = 1_000.0
        const val MAX_ACCURACY_METRES = 30.0
        const val MAX_GAP_SECONDS = 15.0
        const val MAX_METRES_PER_SECOND = 12.0
    }
}
