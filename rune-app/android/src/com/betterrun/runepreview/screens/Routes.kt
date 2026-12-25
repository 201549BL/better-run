package com.betterrun.runepreview.screens

import com.betterrun.runepreview.recorder.RoutePoint

private const val LIVE_FIXES = 600
private const val PREVIEW_PARTS = 12

/** The newest part of the route. The whole one is drawn when the run is reviewed. */
internal fun liveRoute(route: List<List<RoutePoint>>): List<List<Coordinate>> {
    var room = LIVE_FIXES
    val newest = route.asReversed().mapNotNull { stretch ->
        stretch.takeLast(room).takeIf { it.size > 1 }?.also { room -= it.size }
    }
    return coordinates(newest.asReversed())
}

internal fun coordinates(route: List<List<RoutePoint>>) = route.map { stretch -> stretch.map { Coordinate(it.latitude, it.longitude) } }

/** At most twelve stretches with twelve points each, spread over the whole route. History draws one per run. */
internal fun routePreview(route: List<List<RoutePoint>>): List<List<Coordinate>> {
    val stretches = route.size.coerceAtMost(PREVIEW_PARTS)
    return coordinates(List(stretches) { index ->
        val stretch = route[index * route.size / stretches]
        val points = stretch.size.coerceAtMost(PREVIEW_PARTS)
        List(points) { point -> stretch[point * (stretch.size - 1) / (points - 1)] }
    })
}
