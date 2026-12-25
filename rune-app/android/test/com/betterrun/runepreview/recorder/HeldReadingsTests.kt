package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class HeldReadingsTests {
    private fun reading(number: Int, body: String = "{}") = Reading("locations", "gps:$number", body, Mark(number.toDouble(), number.toDouble(), "a"))

    @Test fun `a failed write keeps every reading in order for the next one`() {
        val held = HeldReadings()
        val written = mutableListOf<String>()
        for (number in 1..3) {
            held.hold(reading(number))
            assertFailsWith<StorageError> { held.save { throw StorageError(StorageFailure.FULL, Exception()) } }
        }
        assertEquals(3.0, held.lastReceived?.utc)

        held.hold(reading(4))
        held.save { readings -> written += readings.map { it.id } }
        assertEquals(listOf("gps:1", "gps:2", "gps:3", "gps:4"), written)
        assertTrue(held.isEmpty)
        assertNull(held.lastReceived)
    }

    @Test fun `a saved reading is not written again`() {
        val held = HeldReadings()
        held.hold(reading(1))
        held.save { }
        held.save { assertEquals(emptyList(), it) }
    }

    @Test fun `the reading that reaches the limit is kept and a write makes room again`() {
        val held = HeldReadings()
        for (number in 1..999) held.hold(reading(number))
        assertFalse(held.isFull)
        held.hold(reading(1_000))
        assertTrue(held.isFull)

        assertFailsWith<StorageError> { held.save { throw StorageError(StorageFailure.UNAVAILABLE, Exception()) } }
        assertTrue(held.isFull)
        held.save { assertEquals(1_000, it.size) }
        assertFalse(held.isFull)
    }

    @Test fun `an event waits like a reading but is not one`() {
        val held = HeldReadings()
        held.hold(Reading("events", "1", "{}", Mark(0.0, 0.0, "a")))
        assertFalse(held.isEmpty)
        assertFalse(held.hasObservations)
        held.hold(reading(1))
        assertTrue(held.hasObservations)
    }

    @Test fun `large readings reach the limit in bytes`() {
        val held = HeldReadings()
        val half = "é".repeat(262_144)
        held.hold(reading(1, half))
        assertFalse(held.isFull)
        held.hold(reading(2, half))
        assertTrue(held.isFull)
        held.save { }
        held.hold(reading(3, half))
        assertFalse(held.isFull)
    }
}
