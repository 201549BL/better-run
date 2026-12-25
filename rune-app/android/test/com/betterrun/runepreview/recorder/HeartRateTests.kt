package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals

/** The same packets as in `BluetoothEvidenceTests.swift`. */
internal class HeartRateTests {
    private fun read(vararg bytes: Int) = beatsPerMinute(bytes.map { it.toByte() })

    @Test fun `a complete packet gives a heart rate`() {
        assertEquals(143, read(0, 143))
        assertEquals(70, read(2, 70))
        assertEquals(300, read(0x07, 0x2c, 1))
        assertEquals(300, read(0x1f, 0x2c, 1, 0x34, 0x12, 0, 4, 0xab, 3))
    }

    @Test fun `a packet without a usable reading gives none`() {
        val unusable = mapOf(
            "no flags" to read(), "no heart rate" to read(0), "half a heart rate" to read(1, 80),
            "no energy" to read(8, 80), "half an energy" to read(8, 80, 1),
            "no intervals" to read(16, 80), "half an interval" to read(16, 80, 1), "an interval and a half" to read(16, 80, 1, 2, 3),
            "something after the end" to read(0, 80, 1), "no skin contact" to read(4, 80), "zero" to read(0, 0),
        )
        assertEquals(unusable.keys.associateWith { null }, unusable)
    }
}
