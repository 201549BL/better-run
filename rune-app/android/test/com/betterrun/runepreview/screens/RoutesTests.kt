package com.betterrun.runepreview.screens

import com.betterrun.runepreview.Test
import com.betterrun.runepreview.recorder.Fix
import kotlin.test.assertEquals

internal class RoutesTests {
    private fun stretch(from: Int, count: Int) = List(count) { Fix((from + it) / 10_000.0, 10.0, 5.0, (from + it).toDouble()) }

    @Test fun `the live route keeps its newest fixes`() {
        val route = listOf(stretch(0, 500), stretch(1_000, 400), stretch(2_000, 100))
        val live = liveRoute(route)
        assertEquals(listOf(100, 400, 100), live.map { it.size })
        assertEquals(coordinates(route).map { it.last() }, live.map { it.last() })
        // One fix isn't a line.
        assertEquals(1, liveRoute(listOf(stretch(0, 5), stretch(1_000, 599))).size)
    }

    @Test fun `a preview keeps both ends of a long stretch`() {
        val long = stretch(0, 1_000)
        val preview = routePreview(listOf(long)).single()
        assertEquals(12, preview.size)
        assertEquals(coordinates(listOf(long)).single().let { it.first() to it.last() }, preview.first() to preview.last())
        assertEquals(12, routePreview(List(30) { stretch(it * 10, 2) }).size)
        assertEquals(emptyList(), routePreview(emptyList()))
        val short = listOf(stretch(0, 2), stretch(10, 5))
        assertEquals(coordinates(short), routePreview(short))
    }
}
