package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.math.abs
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class RunProgressTests {
    /** Fixes on a straight line, where one degree is one metre. */
    private fun progress() = RunProgress { from, to -> abs(to.latitude - from.latitude) }
    private fun fix(metres: Double, at: Double, accuracy: Double = 5.0) = Fix(metres, 0.0, accuracy, at)
    private fun RunProgress.add(fix: Fix) = add(fix, activeSeconds = fix.at)
    private fun RunProgress.run(seconds: IntRange, speed: Double = 4.0) = seconds.forEach { add(fix(it * speed, it.toDouble())) }

    @Test fun `a run continues from its saved fixes after a crash`() {
        val live = progress().apply { run(0..400) }
        val saved = (0..400).map { fix(it * 4.0, it.toDouble()) }
        val reopened = progress().apply { addSaved(saved, ActiveTime(listOf(ActiveInterval(0.0, 400.0, 400.0, false)))) }
        assertEquals(1_600.0, reopened.metres)
        assertEquals(live.metres, reopened.metres)
        assertEquals(live.kilometres, reopened.kilometres)
        assertEquals(live.route, reopened.route)

        // Resumed 100 seconds and 400 metres later. That gap isn't active time or distance.
        reopened.endStretch()
        for (second in 500..700) reopened.add(fix(second * 4.0, second.toDouble()), activeSeconds = second - 100.0)
        assertEquals(2_400.0, reopened.metres)
        assertEquals(listOf(Kilometre(1, 250.0), Kilometre(2, 250.0)), reopened.kilometres)
        assertEquals(400.0, reopened.metresInKilometre)
        assertEquals(listOf(401, 201), reopened.route.map { it.size })
    }

    @Test fun `saved fixes outside active recording are left out`() {
        val active = ActiveTime(listOf(ActiveInterval(0.0, 10.0, 10.0, false), ActiveInterval(14.0, 20.0, 6.0, false)))
        val progress = progress().apply { addSaved((0..30).reversed().map { fix(it * 4.0, it.toDouble()) }, active) }
        assertEquals(64.0, progress.metres)
        assertEquals(listOf(11, 7), progress.route.map { it.size })
    }

    @Test fun `distance is unknown until two fixes connect`() {
        val progress = progress()
        assertNull(progress.metres)
        progress.add(fix(0.0, 0.0))
        assertNull(progress.metres)
        progress.add(fix(0.0, 1.0))
        assertEquals(0.0, progress.metres)
    }

    @Test fun `gaps, jumps, bad fixes and pauses are not bridged`() {
        val gap = progress().apply { add(fix(0.0, 0.0)); add(fix(10.0, 15.1)) }
        assertNull(gap.metres)
        val longest = progress().apply { add(fix(0.0, 0.0)); add(fix(180.0, 15.0)) }
        assertEquals(180.0, longest.metres)
        val jump = progress().apply { add(fix(0.0, 0.0)); add(fix(12.1, 1.0)) }
        assertNull(jump.metres)
        val inaccurate = progress().apply { add(fix(0.0, 0.0)); add(fix(4.0, 1.0, accuracy = 30.1)); add(fix(8.0, 2.0)) }
        assertNull(inaccurate.metres)
        val paused = progress().apply { add(fix(0.0, 0.0)); endStretch(); add(fix(4.0, 1.0)) }
        assertNull(paused.metres)
        val backwards = progress().apply { add(fix(0.0, 1.0)); add(fix(4.0, 0.0)) }
        assertNull(backwards.metres)
        assertTrue(listOf(gap, jump, inaccurate, paused, backwards).all { it.route.isEmpty() })
    }

    @Test fun `a kilometre ends between the two fixes that cross it`() {
        val progress = progress().apply { run(0..100, speed = 9.9) }
        progress.add(fix(1_000.0, 102.0))
        assertEquals(listOf(Kilometre(1, 102.0)), progress.kilometres)

        val between = progress().apply { run(0..99, speed = 10.0); add(fix(1_002.0, 100.0)) }
        assertEquals(99.0 + 10.0 / 12.0, between.kilometres.single().seconds, 1e-9)
        assertEquals(between.kilometres.single().seconds, between.kilometreStarted, 1e-9)
        assertEquals(2.0, between.metresInKilometre, 1e-9)
    }
}
