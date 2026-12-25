package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class RunProgressTests {
    /** Fixes on a line to the north, where one degree is this many metres. */
    private val metresPerDegree = metresBetween(RoutePoint(0.0, 0.0), RoutePoint(1.0, 0.0))
    private fun fix(metres: Double, at: Double, accuracy: Double = 5.0) =
        GpsFix("gps:$at", Mark(at, at, "a"), at, metres / metresPerDegree, 0.0, accuracy)

    private fun progress(vararg fixes: GpsFix) = RunProgress().apply { for (fix in fixes) add(fix, fix.observedAt) }
    private fun RunProgress.run(seconds: IntRange, speed: Double) = seconds.forEach { add(fix(it * speed, it.toDouble()), it.toDouble()) }

    @Test fun `distance follows the shape of the earth`() {
        assertEquals(111_195.08, metresPerDegree, 0.01)
        // A degree to the east is half as long this far north.
        assertEquals(55_597.54, metresBetween(RoutePoint(60.0, 10.0), RoutePoint(60.0, 11.0)), 5.0)
        assertEquals(0.0, metresBetween(RoutePoint(60.0, 10.0), RoutePoint(60.0, 10.0)))
    }

    @Test fun `distance is unknown until two fixes connect`() {
        assertNull(progress().metres)
        assertNull(progress(fix(0.0, 0.0)).metres)
        assertEquals(0.0, progress(fix(0.0, 0.0), fix(0.0, 1.0)).metres)
    }

    @Test fun `gaps, jumps, bad fixes and pauses are not bridged`() {
        val unconnected = mapOf(
            "gap" to progress(fix(0.0, 0.0), fix(10.0, 15.1)),
            "jump" to progress(fix(0.0, 0.0), fix(12.1, 1.0)),
            "inaccurate" to progress(fix(0.0, 0.0), fix(4.0, 1.0, accuracy = 30.1), fix(8.0, 2.0)),
            "paused" to progress(fix(0.0, 0.0)).apply { endStretch(); add(fix(4.0, 1.0), 1.0) },
            "backwards" to progress(fix(0.0, 1.0), fix(4.0, 0.0)),
            "another launch" to progress(fix(0.0, 0.0), fix(4.0, 1.0).copy(delivered = Mark(1.0, 1.0, "b"))),
        )
        for ((name, progress) in unconnected) {
            assertNull(progress.metres, name)
            assertTrue(progress.route.isEmpty(), name)
        }
        assertEquals(179.9, progress(fix(0.0, 0.0), fix(179.9, 15.0)).metres ?: 0.0, 1e-6)
    }

    @Test fun `after a jump, distance starts again from the next fix`() {
        val jumped = progress(fix(0.0, 0.0), fix(3.0, 1.0), fix(500.0, 2.0), fix(503.0, 3.0), fix(506.0, 4.0))
        assertEquals(6.0, jumped.metres ?: 0.0, 1e-6)
        assertEquals(listOf(2, 2), jumped.route.map { it.size })
    }

    @Test fun `a kilometre ends between the two fixes that cross it`() {
        val between = progress().apply { run(0..99, speed = 10.0); add(fix(1_002.0, 100.0), 100.0) }
        assertEquals(99.0 + 10.0 / 12.0, between.kilometres.single().seconds, 1e-6)
        assertEquals(between.kilometres.single().seconds, between.kilometreStarted, 1e-6)
        assertEquals(2.0, between.metresInKilometre, 1e-6)

        val exact = progress().apply { run(0..100, speed = 10.0) }
        assertEquals(listOf(1), exact.kilometres.map { it.number })
        assertEquals(0.0, exact.metresInKilometre, 1e-6)
    }

    @Test fun `pace needs a hundred metres and some time`() {
        assertNull(secondsPerKilometre(99.9, 30.0))
        assertEquals(300.0, secondsPerKilometre(100.0, 30.0))
        assertNull(secondsPerKilometre(100.0, 0.0))
        assertNull(secondsPerKilometre(null, 30.0))
        assertNull(secondsPerKilometre(100.0, null))
    }
}
