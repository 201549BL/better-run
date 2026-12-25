package com.betterrun.runepreview.recorder

import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

// What counts as distance, on the screen during a run and in the finished one. `RunMetricsCalculator.swift` has
// the same rules and numbers.

internal data class RoutePoint(val latitude: Double, val longitude: Double)

internal val GpsFix.point get() = RoutePoint(latitude, longitude)

/** How one fix follows the one before it. */
internal sealed interface Step {
    data class Connected(val metres: Double) : Step

    /** Too long has passed to know which way the runner went. */
    data object Gap : Step

    /** Nobody runs that fast, so one of the two positions is wrong. */
    data object Jump : Step
}

internal fun step(from: GpsFix, to: GpsFix): Step {
    val seconds = to.observedAt - from.observedAt
    if (seconds <= 0 || seconds > MAX_GAP_SECONDS || from.delivered.epoch != to.delivered.epoch) return Step.Gap
    val metres = metresBetween(from.point, to.point)
    return if (metres <= MAX_METRES_PER_SECOND * seconds + ROUNDING_TOLERANCE) Step.Connected(metres) else Step.Jump
}

/** Whether the phone knew well enough where it was. */
internal val GpsFix.isUsable
    get() = latitude in -90.0..90.0 && longitude in -180.0..180.0 && horizontalAccuracy in 0.0..MAX_ACCURACY_METRES

/** The haversine distance. Android's own function uses another shape of the earth, so it gives other numbers. */
internal fun metresBetween(from: RoutePoint, to: RoutePoint): Double {
    val radians = Math.PI / 180
    val north = (to.latitude - from.latitude) * radians
    val east = (to.longitude - from.longitude) * radians
    val a = sin(north / 2).pow(2) + cos(from.latitude * radians) * cos(to.latitude * radians) * sin(east / 2).pow(2)
    return EARTH_RADIUS_METRES * 2 * atan2(sqrt(a.coerceIn(0.0, 1.0)), sqrt((1 - a).coerceAtLeast(0.0)))
}

/** Null when it isn't known, or when the distance is too short to say. */
internal fun secondsPerKilometre(metres: Double?, seconds: Double?): Double? =
    if (metres == null || seconds == null || metres < MIN_PACE_METRES || seconds <= 0) null else seconds / metres * 1_000

internal const val KILOMETRE = 1_000.0

/** Absorbs what is lost when numbers are added up. */
internal const val ROUNDING_TOLERANCE = 0.000001

/** One step that counts, in seconds of active time. [stretch] tells which part of the route it belongs to. */
internal data class DistanceEdge(
    val start: Double, val end: Double, val metres: Double, val stretch: Int,
    /** What the phone measured itself, in metres per second. It says better than two positions whether someone stood still. */
    val speed: Double?,
)

/** The steps of a finished run that count, and the route they draw. */
internal data class DistancePath(val edges: List<DistanceEdge>, val route: List<List<RoutePoint>>) {
    /** Null until two fixes connect. Having no evidence of distance isn't the same as zero. */
    val metres: Double? = if (edges.isEmpty()) null else edges.sumOf { it.metres }
}

internal fun distancePath(locations: List<GpsFix>, timeline: ActiveTimeline, clocks: ClockTimeline): DistancePath {
    val edges = mutableListOf<DistanceEdge>()
    val route = mutableListOf<MutableList<RoutePoint>>()
    var previous: GpsFix? = null
    var previousPiece: ActivePiece? = null
    var isConnected = false
    for ((observedAt, together) in locations.groupBy { it.observedAt }.toSortedMap()) {
        val fix = together.minWith(compareBy<GpsFix> { it.delivered.uptime }.thenBy { it.id })
        // Two positions at the same moment contradict each other.
        val isKnown = together.all {
            it.isUsable && it.point == fix.point && it.delivered.epoch == fix.delivered.epoch && clocks.validUntil(it.delivered) != null
        }
        val piece = timeline.piece(observedAt).takeIf { isKnown }
        val from = previous.takeIf { piece != null && previousPiece === piece }
        val step = if (from == null || !clocks.agree(from.delivered, fix.delivered)) Step.Gap else step(from, fix)
        if (from != null && piece != null && step is Step.Connected) {
            if (!isConnected) route.add(mutableListOf(from.point))
            route.last().add(fix.point)
            val speeds = listOfNotNull(from.speed, fix.speed).filter { it in 0.0..MAX_METRES_PER_SECOND }
            edges.add(DistanceEdge(
                piece.window.activeTime(from.observedAt), piece.window.activeTime(observedAt), step.metres, route.lastIndex,
                speeds.average().takeIf { speeds.size == 2 },
            ))
        }
        isConnected = step is Step.Connected
        // After a jump, either position may be the wrong one. Distance starts again from the next fix.
        previous = fix.takeIf { piece != null && step != Step.Jump }
        previousPiece = piece
    }
    return DistancePath(edges.sortedBy { it.start }, route)
}

private const val EARTH_RADIUS_METRES = 6_371_008.8
private const val MAX_ACCURACY_METRES = 30.0
private const val MAX_GAP_SECONDS = 15.0
private const val MAX_METRES_PER_SECOND = 12.0
private const val MIN_PACE_METRES = 100.0
