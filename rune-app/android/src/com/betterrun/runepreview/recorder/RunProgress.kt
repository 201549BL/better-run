package com.betterrun.runepreview.recorder

/** [seconds] is the active time it took. */
internal data class Kilometre(val number: Int, val seconds: Double)

/** Adds up the distance, kilometres and route of a run, one step at a time. */
internal class RunProgress() {
    private var last: GpsFix? = null
    private var lastActiveSeconds = 0.0
    private var isConnected = false
    private val stretches = mutableListOf<MutableList<RoutePoint>>()
    private val completed = mutableListOf<Kilometre>()

    /** Continues from what was saved. The next fix starts a new stretch. */
    constructor(saved: DistancePath) : this() {
        for (edge in saved.edges) grow(edge.metres, edge.start, edge.end)
        saved.route.mapTo(stretches) { it.toMutableList() }
    }

    /** Null until two fixes connect. Having no evidence of distance isn't the same as zero. */
    var metres: Double? = null
        private set

    /** Active time when the current kilometre began. */
    var kilometreStarted = 0.0
        private set
    val kilometres: List<Kilometre> get() = completed
    val metresInKilometre get() = ((metres ?: 0.0) - completed.size * KILOMETRE).coerceAtLeast(0.0)

    /** Unbroken stretches of the route, each with two points or more. */
    val route: List<List<RoutePoint>> get() = stretches

    /** Adds a fix that was measured while the run was active, after [activeSeconds] of active time. */
    fun add(fix: GpsFix, activeSeconds: Double) {
        val from = last
        val step = if (from == null || !fix.isUsable) Step.Gap else step(from, fix)
        if (from != null && step is Step.Connected) {
            if (!isConnected) stretches.add(mutableListOf(from.point))
            stretches.last().add(fix.point)
            grow(step.metres, lastActiveSeconds, activeSeconds)
        }
        isConnected = step is Step.Connected
        // After a jump, either position may be the wrong one. Distance starts again from the next fix.
        last = fix.takeIf { it.isUsable && step != Step.Jump }
        lastActiveSeconds = activeSeconds
    }

    /** The next fix starts a new stretch, so a pause or an interruption is never bridged. */
    fun endStretch() {
        last = null
    }

    /** No step is as long as a kilometre, so it completes one at most. */
    private fun grow(step: Double, from: Double, to: Double) {
        val before = metres ?: 0.0
        metres = before + step
        val boundary = (completed.size + 1) * KILOMETRE
        if (step <= 0 || before + step < boundary - ROUNDING_TOLERANCE) return
        val crossed = from + ((boundary - before) / step).coerceIn(0.0, 1.0) * (to - from)
        completed.add(Kilometre(completed.size + 1, crossed - kilometreStarted))
        kilometreStarted = crossed
    }
}
