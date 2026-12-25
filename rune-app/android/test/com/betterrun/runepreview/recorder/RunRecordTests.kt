package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class RunRecordTests {
    private fun mark(at: Double, epoch: String = "a") = Mark(1_000 + at, at, epoch)
    private val started = RunRecord.started("run", "first", mark(0.0), 3_600, HeartRateChoice.GpsOnly)
    private val paused = assertNotNull(started.paused(mark(10.0), mark(0.0)))
    private val resumed = assertNotNull(paused.resumed(mark(25.0), paused.generation))
    private val reviewing = assertNotNull(resumed.reviewed(mark(30.0), mark(25.0)))

    @Test fun `active time leaves out a pause`() {
        assertEquals(ActiveInterval(1_000.0, null, 0.0, false), started.intervals.single())
        assertEquals(10.0, paused.activeSeconds)
        assertNull(paused.endedAt)
        assertEquals(15.0, reviewing.activeSeconds)
        assertEquals(listOf(ActiveInterval(1_000.0, 1_010.0, 10.0, false), ActiveInterval(1_025.0, 1_030.0, 5.0, false)), reviewing.intervals)
        assertEquals(1_030.0, reviewing.endedAt)
        assertEquals(listOf(1, 2, 3, 4), listOf(started, paused, resumed, reviewing).map { it.revision })
    }

    @Test fun `only a change that the state allows is made`() {
        val interrupted = assertNotNull(started.interrupted(mark(8.0), mark(0.0)))
        val saved = assertNotNull(reviewing.saved())
        val runs = listOf(started, paused, interrupted, reviewing, saved, assertNotNull(reviewing.discarded()))
        assertEquals(RunState.entries.toList(), runs.map { it.state })

        fun allowed(change: (RunRecord) -> RunRecord?) = runs.filter { change(it) != null }.map { it.state }
        val now = mark(60.0)
        assertEquals(listOf(RunState.RECORDING), allowed { it.paused(now, null) })
        assertEquals(listOf(RunState.PAUSED, RunState.INTERRUPTED, RunState.REVIEWING), allowed { it.resumed(now, "next") })
        assertEquals(listOf(RunState.RECORDING, RunState.PAUSED), allowed { it.interrupted(now, null) })
        assertEquals(listOf(RunState.RECORDING, RunState.PAUSED, RunState.INTERRUPTED), allowed { it.reviewed(now, null) })
        assertEquals(listOf(RunState.REVIEWING), allowed { it.saved() })
        assertEquals(listOf(RunState.INTERRUPTED, RunState.REVIEWING), allowed { it.discarded() })
    }

    @Test fun `a run that stopped by itself ends where it was last known to be`() {
        // The app was killed, so nothing says when the runner last started. What was saved stays.
        val stored = started.reached(mark(8.0), mark(0.0))
        assertNull(stored.intervals.single().end)
        val interrupted = assertNotNull(stored.interrupted(stored.checkpoint, activeFrom = null))
        assertEquals(ActiveInterval(1_000.0, 1_008.0, 8.0, false), interrupted.intervals.single())
        assertEquals(1_008.0, interrupted.endedAt)
        // Reviewing it an hour later doesn't make it longer.
        val reviewed = assertNotNull(interrupted.reviewed(mark(3_600.0, "b"), null))
        assertEquals(8.0, reviewed.activeSeconds)
        assertEquals(listOf(1_008.0, 1_008.0), listOf(reviewed.endedAt, reviewed.checkpoint.utc))
        assertEquals(1_008.0, assertNotNull(reviewed.saved()).endedAt)
    }

    @Test fun `a resumed run has no end again`() {
        val again = assertNotNull(reviewing.resumed(mark(90.0, "b"), "second"))
        assertNull(again.endedAt)
        assertEquals("second", again.generation)
        assertEquals(15.0, again.activeSeconds)
        assertEquals(1_120.0, assertNotNull(again.reviewed(mark(120.0, "b"), mark(90.0, "b"))).endedAt)
    }

    @Test fun `a wall clock that moved more than two seconds is noted and does not change active time`() {
        fun after(utc: Double, epoch: String = "a") = started.reached(Mark(utc, 10.0, epoch), mark(0.0)).intervals.single()
        assertEquals(10.0, after(1_012.0).seconds)
        assertFalse(after(1_012.0).clockAmbiguous)
        assertEquals(10.0, after(1_012.1).seconds)
        assertTrue(after(1_012.1).clockAmbiguous)
        assertTrue(after(1_007.9).clockAmbiguous)
        // Two launches of the app have no monotonic clock in common.
        assertEquals(0.0, after(1_010.0, "b").seconds)
        assertTrue(after(1_010.0, "b").clockAmbiguous)
    }
}
