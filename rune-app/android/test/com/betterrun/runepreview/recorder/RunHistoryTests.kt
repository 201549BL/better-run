package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

internal class RunHistoryTests {
    @Test fun `a failed read is never an empty history`() {
        assertNotNull(RunHistory<String>().readFailed().issue)
        assertNull(RunHistory<String>().issue)
    }

    @Test fun `a failed read keeps the runs from the last one that worked`() {
        val history = RunHistory(listOf("first", "second")).readFailed()
        assertEquals(listOf("first", "second"), history.runs)
        assertNotNull(history.issue)
    }

    @Test fun `runs that could not be read are counted beside the others`() {
        assertEquals("One run on this phone couldn’t be read. It hasn’t been deleted.", RunHistory(listOf("first"), unreadable = 1).issue)
        assertEquals("2 runs on this phone couldn’t be read. They haven’t been deleted.", RunHistory(listOf("first"), unreadable = 2).issue)
    }
}
