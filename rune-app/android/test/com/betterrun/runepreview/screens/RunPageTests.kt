package com.betterrun.runepreview.screens

import com.betterrun.runepreview.Test
import com.betterrun.runepreview.recorder.Fixtures
import com.betterrun.runepreview.recorder.RunState
import kotlin.test.assertEquals

internal class RunPageTests {
    private val recording = Fixtures.recording("splits.json")
    private fun inState(state: RunState) = recording.copy(run = recording.run.copy(state = state))

    @Test fun `a finished run shows moving time and pace, and the last split's distance`() {
        val page = finishedPage(recording)
        assertEquals(OpenRun.Kind.SAVED, page.kind)
        with(page.screen) {
            assertEquals(listOf("1.41 km", "5:33 /km", "0:09:20"), listOf(distance, pace, elapsedTime))
            assertEquals(Metric("Moving time", "0:07:50"), time)
            assertEquals(listOf(Metric("1 km", "5:33 /km"), Metric("0.41 km", "5:33 /km")), splits)
            assertEquals(listOf(Metric("Average", "136 bpm"), Metric("Maximum", "160 bpm"), Metric("Coverage", "0:02:45")), heartRate)
            assertEquals(listOf("Heart rate has gaps. The average uses covered active time."), notices)
            assertEquals("November 14, 2023 · 23:13", date)
        }
        assertEquals(page.screen.time, activity(recording).time)
        assertEquals(OpenRun.Kind.REVIEW, finishedPage(inState(RunState.REVIEWING)).kind)
    }

    @Test fun `an unfinished run shows active time`() {
        val page = diagnosticsPage(inState(RunState.PAUSED), listOf("GPS ready")).screen
        assertEquals(Metric("Active time", "0:08:50"), page.time)
        assertEquals("6:16 /km", page.pace)
        assertEquals(listOf("6:33 /km", "5:33 /km"), page.splits.map { it.value })
        assertEquals(listOf("GPS ready", "113 committed GPS fixes", "81 committed heart-rate packets"), page.notices)
        val nothing = diagnosticsPage(null, emptyList()).screen
        assertEquals(listOf("Unavailable", "Unavailable", null), listOf(nothing.distance, nothing.pace, nothing.date))
    }

    @Test fun `a short run has no pace, and one without distance says so`() {
        val short = finishedPage(Fixtures.recording("bluetooth-r10.json")).screen
        assertEquals(listOf("0.02 km", "Unavailable"), listOf(short.distance, short.pace))
        assertEquals(listOf(Metric("0.02 km", "Unavailable")), short.splits)
        val empty = finishedPage(Fixtures.recording("empty.json")).screen
        assertEquals(listOf("Unavailable", "Unavailable"), listOf(empty.distance, empty.pace))
        assertEquals(emptyList(), empty.splits + empty.heartRate)
        assertEquals(Metric("Moving time", "0:00:20"), empty.time)
        val unknown = recording.copy(run = recording.run.copy(activeSeconds = -1.0))
        assertEquals(Metric("Elapsed time", "0:09:20"), finishedPage(unknown).screen.time)
    }
}
