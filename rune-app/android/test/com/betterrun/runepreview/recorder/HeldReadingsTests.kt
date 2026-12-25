package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class HeldReadingsTests {
    private fun mark(number: Int) = Mark(number.toDouble(), number.toDouble(), "a")
    private fun reading(number: Int) = GpsFix("gps:$number", mark(number), number.toDouble(), 59.0, 10.0, 5.0)
    private fun packet(number: Int, size: Int) = HeartRatePacket("$number", mark(number), CaptureSource("belt", "Belt", null), List(size) { 0 })

    @Test fun `a failed write keeps every reading in order for the next one`() {
        val held = HeldReadings()
        val written = mutableListOf<String>()
        for (number in 1..3) {
            held.hold(reading(number))
            assertFailsWith<StorageError> { held.save { throw StorageError(StorageFailure.FULL, Exception()) } }
        }
        assertEquals(3.0, held.lastDelivered?.utc)

        held.hold(reading(4))
        held.save { readings -> written += readings.map { it.id } }
        assertEquals(listOf("gps:1", "gps:2", "gps:3", "gps:4"), written)
        assertTrue(held.isEmpty)
        assertNull(held.lastDelivered)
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
        held.hold(RecordingEvent("1", mark(0), EventKind.PAUSE))
        assertFalse(held.isEmpty)
        assertFalse(held.hasObservations)
        held.hold(reading(1))
        assertTrue(held.hasObservations)
    }

    @Test fun `large packets reach the limit in bytes`() {
        val held = HeldReadings()
        held.hold(packet(1, 524_288))
        assertFalse(held.isFull)
        held.hold(packet(2, 524_288))
        assertTrue(held.isFull)
        held.save { }
        held.hold(packet(3, 524_288))
        assertFalse(held.isFull)
    }
}
