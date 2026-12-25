package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals

internal class StorageNoticeTests {
    @Test fun `the notice says what still works and what to do`() {
        assertEquals(
            "This phone’s storage is full. Your run is still being recorded. Free some space and keep the app open.",
            storageNotice(StorageFailure.FULL, Capture.RUNNING),
        )
        assertEquals(
            "This phone can’t save right now. New GPS and heart rate aren’t being recorded. Keep the app open while it tries again.",
            storageNotice(StorageFailure.UNAVAILABLE, Capture.STOPPED),
        )
        assertEquals("This phone’s storage is full. Free some space, then try again.", storageNotice(StorageFailure.FULL, Capture.IDLE))
    }

    @Test fun `a paused run is not called recorded`() {
        assertEquals(
            "This phone’s storage is full. Your run is paused. Free some space and keep the app open.",
            storageNotice(StorageFailure.FULL, Capture.PAUSED),
        )
    }

    @Test fun `only a recording that takes readings is called recorded`() {
        for (failure in StorageFailure.entries) for (capture in Capture.entries) {
            assertEquals(capture == Capture.RUNNING, "still being recorded" in storageNotice(failure, capture))
        }
    }
}
