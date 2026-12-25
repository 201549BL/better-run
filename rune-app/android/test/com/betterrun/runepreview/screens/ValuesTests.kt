package com.betterrun.runepreview.screens

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** The expected texts are what Swift gives for the same numbers. */
internal class ValuesTests {
    @Test fun `durations round to the nearest second`() {
        assertEquals(listOf("0:00:00", "0:00:01", "0:00:01", "1:00:00"), listOf(0.49, 0.5, 1.4, 3_599.6).map(::duration))
    }

    @Test fun `distance rounds the way the iPhone does`() {
        assertEquals(listOf("1.40", "1.42", "0.12", "1.00"), listOf(1_405.0, 1_415.0, 125.0, 995.0).map(::kilometres))
        assertEquals("Unavailable", distanceOrUnavailable(null))
    }

    @Test fun `pace rounds to the nearest second and needs a hundred metres`() {
        assertEquals("5:33", pace(1_410.0, 470.0))
        assertEquals("5:00", pace(100.0, 30.0))
        assertNull(pace(99.9, 30.0))
        assertEquals("Unavailable", paceOrUnavailable(null, 30.0))
    }
}
