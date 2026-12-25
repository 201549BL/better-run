package com.betterrun.runepreview

import com.betterrun.runepreview.recorder.Fix
import com.betterrun.runepreview.recorder.RunProgress
import org.json.JSONArray

private const val LIVE_ROUTE_FIXES = 600

internal fun routeJson(route: List<List<Fix>>) = JSONArray(route.map { stretch ->
    JSONArray(stretch.map { json("lat" to it.latitude, "lon" to it.longitude) })
})

/** The newest part of the route. The whole one is drawn when the run is reviewed. */
internal fun liveRoute(progress: RunProgress): JSONArray {
    var room = LIVE_ROUTE_FIXES
    val newest = progress.route.asReversed().mapNotNull { stretch ->
        stretch.takeLast(room).takeIf { it.size > 1 }?.also { room -= it.size }
    }
    return routeJson(newest.asReversed())
}

internal fun liveSplitPace(progress: RunProgress, activeSeconds: Double) =
    pace(progress.metresInKilometre, activeSeconds - progress.kilometreStarted)

/** The last three kilometres, including the one being run. */
internal fun liveSplits(progress: RunProgress, activeSeconds: Double): JSONArray {
    val completed = progress.kilometres.map { split(it.number, pace(1_000.0, it.seconds)) }
    if (progress.metresInKilometre <= 0.0) return JSONArray(completed.takeLast(3))
    return JSONArray(completed.takeLast(2) + split(completed.size + 1, liveSplitPace(progress, activeSeconds)))
}

private fun split(ordinal: Int, value: String) = json(
    "label" to "Kilometre $ordinal", "value" to (value.takeUnless { it == "Unavailable" } ?: "–:––"),
)
