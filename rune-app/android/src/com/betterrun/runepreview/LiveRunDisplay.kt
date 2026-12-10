package com.betterrun.runepreview

import android.location.Location
import org.json.JSONArray
import org.json.JSONObject

/** A bounded preview of already accepted fixes. Archived routes are derived from the saved run. */
internal class LiveRunDisplay {
    private data class Fix(val seconds: Double, val metres: Double, val location: Location)

    private var runId: String? = null
    private var last: Fix? = null
    private val points = ArrayDeque<JSONObject?>()
    private val completed = ArrayDeque<JSONObject>()
    private var completedKilometres = 0
    private var splitStarted = 0.0
    private var route = JSONArray()

    fun update(id: String?, location: Location?, metres: Double, seconds: Double) {
        if (id != runId) {
            runId = id
            last = null
            points.clear()
            completed.clear()
            completedKilometres = 0
            splitStarted = 0.0
            route = JSONArray()
        }
        if (id == null || location == null) {
            last = null
            return
        }
        val previous = last
        if (previous?.location?.elapsedRealtimeNanos == location.elapsedRealtimeNanos) return
        val continuous = previous != null && (location.elapsedRealtimeNanos - previous.location.elapsedRealtimeNanos) in 1..15_000_000_000L &&
            (metres > previous.metres || previous.location.distanceTo(location) <= 1.0f)
        if (!continuous && points.isNotEmpty()) points.addLast(null)
        points.addLast(locationPoint(location))
        while (points.size > 600) points.removeFirst()
        last = Fix(seconds, metres, location)

        var segment = JSONArray()
        route = JSONArray()
        for (point in points) {
            if (point != null) segment.put(point)
            else {
                if (segment.length() > 1) route.put(segment)
                segment = JSONArray()
            }
        }
        if (segment.length() > 1) route.put(segment)

        val kilometre = (metres / 1_000).toInt()
        if (kilometre <= completedKilometres || previous == null || metres <= previous.metres) return
        val fraction = ((kilometre * 1_000 - previous.metres) / (metres - previous.metres)).coerceIn(0.0, 1.0)
        val crossing = previous.seconds + fraction * (seconds - previous.seconds)
        completed.addLast(split(kilometre, pace(1_000.0, crossing - splitStarted)))
        if (completed.size > 3) completed.removeFirst()
        completedKilometres = kilometre
        splitStarted = crossing
    }

    fun route() = route

    fun splitPace(metres: Double, seconds: Double) = pace(metres - completedKilometres * 1_000, seconds - splitStarted)

    fun splits(metres: Double, seconds: Double): JSONArray {
        val partial = metres - completedKilometres * 1_000
        if (partial <= 0.0) return JSONArray(completed.toList())
        return JSONArray(completed.takeLast(2) + split(completedKilometres + 1, splitPace(metres, seconds)))
    }

    private fun split(ordinal: Int, value: String) = json(
        "label" to "Kilometre $ordinal", "value" to (value.takeUnless { it == "Unavailable" } ?: "–:––"),
    )
}

internal fun locationPoint(location: Location) = json("lat" to location.latitude, "lon" to location.longitude)
