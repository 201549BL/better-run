package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

internal class ActiveTimeTests {
    private val time = ActiveTime(listOf(
        ActiveInterval(100.0, 200.0, 100.0, clockAmbiguous = false),
        ActiveInterval(300.0, 340.0, 20.0, clockAmbiguous = false),
        ActiveInterval(400.0, 500.0, 100.0, clockAmbiguous = true),
    ))

    @Test fun `active time leaves out pauses and follows the monotonic clock`() {
        assertEquals(ActiveMoment(0, 50.0), time.at(150.0))
        assertEquals(ActiveMoment(1, 110.0), time.at(320.0))
    }

    @Test fun `a moment outside active recording has no active time`() {
        assertNull(time.at(99.9))
        assertNull(time.at(250.0))
        assertNull(time.at(600.0))
    }

    @Test fun `a clock change makes the moment unknown`() = assertNull(time.at(450.0))

    @Test fun `an interval with no length keeps the time before it`() {
        val empty = ActiveTime(listOf(ActiveInterval(0.0, 10.0, 10.0, false), ActiveInterval(20.0, 20.0, 0.0, false)))
        assertEquals(ActiveMoment(1, 10.0), empty.at(20.0))
    }
}
