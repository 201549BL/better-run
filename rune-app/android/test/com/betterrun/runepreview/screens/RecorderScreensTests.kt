package com.betterrun.runepreview.screens

import com.betterrun.runepreview.Test
import com.betterrun.runepreview.recorder.GpsFix
import com.betterrun.runepreview.recorder.Mark
import com.betterrun.runepreview.recorder.RunProgress
import kotlin.test.assertEquals
import kotlin.test.assertNull

internal class RecorderScreensTests {
    private fun ready(gps: GpsState = GpsState.READY, belt: BeltState = Samples.noBelt, canStart: Boolean = true) =
        readyScreen(gps, accuracyMetres = 5, belt, canStart, alert = null, notices = emptyList())

    private fun running(paused: Boolean = false, seconds: Double = 800.0, progress: RunProgress? = Samples.progress(), belt: BeltState = Samples.noBelt, canRetrySave: Boolean = false) =
        runningScreen(paused, seconds, progress, GpsState.READY, accuracyMetres = 5, belt, canRetrySave, alert = null, notices = emptyList())

    private fun fix(seconds: Double, latitude: Double) = GpsFix("gps:$seconds", Mark(seconds, seconds, "a"), seconds, latitude, 0.0, 5.0)

    private fun Button.summary() = Triple(command, label, style)

    @Test fun `Start says whether heart rate will be recorded`() {
        val without = Button(Command.START_WITHOUT_HEART_RATE, "Start without heart rate", true, Style.PRIMARY)
        assertEquals(listOf(without), ready().controls)
        assertEquals(listOf(without), ready(belt = Samples.chestBelt.copy(ready = false)).controls)
        assertEquals(listOf(Button(Command.START, "Start", true, Style.PRIMARY)), ready(belt = Samples.chestBelt).controls)
    }

    @Test fun `Start waits for GPS and for the search for an unfinished run`() {
        for (gps in GpsState.entries) assertEquals(gps == GpsState.READY, ready(gps).controls.single().enabled)
        assertEquals(false, ready(canStart = false).controls.single().enabled)
    }

    @Test fun `GPS offers what would help`() {
        assertEquals(
            listOf("Allow location", "Turn on location", null, null),
            listOf(GpsState.NO_PERMISSION, GpsState.OFF, GpsState.SEARCHING, GpsState.READY).map { ready(it).gps.action?.label },
        )
        assertEquals("5 m", ready().gps.accuracy)
        assertNull(ready(GpsState.SEARCHING).gps.accuracy)
    }

    @Test fun `the belt card fits what is chosen and whether a run is going on`() {
        assertEquals("Wear your belt in open connection mode.", ready().belt.status)
        assertEquals(listOf(Command.FIND_BELTS to Style.PRIMARY), ready().belt.actions.map { it.command to it.style })
        val chosen = ready(belt = Samples.chestBelt).belt
        assertEquals("Chest belt", chosen.status)
        assertEquals("151 bpm", chosen.heartRate)
        assertEquals(
            listOf(Command.FIND_BELTS to Style.PRIMARY, Command.FORGET_BELT to Style.SECONDARY),
            chosen.actions.map { it.command to it.style },
        )

        val nearby = listOf(NearbyBelt("A", "Another belt"))
        assertEquals(Belt("GPS only", null, null, emptyList(), emptyList()), running(belt = Samples.noBelt.copy(nearby = nearby)).belt)
        assertEquals("Chest belt", running(belt = Samples.chestBelt).belt.status)
        assertNull(running(belt = Samples.chestBelt.copy(ready = false)).belt.heartRate)
    }

    @Test fun `Pause and Resume lead, and Finish follows`() {
        val finish = Triple(Command.REVIEW, "Finish", Style.SECONDARY)
        assertEquals(listOf(Triple(Command.PAUSE, "Pause", Style.PRIMARY), finish), running().controls.map { it.summary() })
        assertEquals(listOf(Triple(Command.RESUME, "Resume", Style.PRIMARY), finish), running(paused = true).controls.map { it.summary() })
        assertEquals(RecordState.PAUSED, running(paused = true).state)
    }

    @Test fun `saving can be retried only when something waits`() {
        assertEquals(listOf(Command.SHOW_DIAGNOSTICS), running().more.map { it.command })
        assertEquals(listOf(Command.RETRY_SAVE, Command.SHOW_DIAGNOSTICS), running(canRetrySave = true).more.map { it.command })
    }

    @Test fun `unknown distance and pace are left out, and a new run starts at zero`() {
        val unknown = running(progress = null)
        assertEquals(listOf(null, null, null), listOf(unknown.distance, unknown.pace, unknown.splitPace))
        assertEquals(emptyList(), unknown.splits)
        val oneFix = RunProgress().apply { add(fix(0.0, 0.0), 0.0) }
        assertNull(running(progress = oneFix).distance)
        assertEquals("0.00", ready().distance)
        assertNull(ready().pace)
    }

    @Test fun `a short distance has no pace yet`() {
        val short = RunProgress().apply {
            add(fix(0.0, 0.0), 0.0)
            add(fix(10.0, 0.00045), 10.0)
        }
        val screen = running(seconds = 10.0, progress = short)
        assertEquals("0.05", screen.distance)
        assertNull(screen.pace)
        assertEquals(listOf(Metric("Kilometre 1", "–:––")), screen.splits)
    }

    @Test fun `a stopped run says why and offers what is left to do`() {
        fun screen(stopped: Stopped, retry: Boolean = false) = recoveryScreen(stopped, 65.0, metres = 1_234.0, retry, notices = emptyList())
        assertEquals(
            listOf(Command.RESUME, Command.REVIEW, Command.DISCARD, Command.RETRY_SAVE, Command.SHOW_DIAGNOSTICS),
            screen(Stopped.INTERRUPTED, retry = true).actions.map { it.command },
        )
        val finished = screen(Stopped.FINISHED)
        assertEquals(listOf(Button(Command.REVIEW, "Review run", style = Style.PRIMARY)), finished.actions)
        assertEquals(listOf("Ready to review", "0:01:05", "1.23 km"), listOf(finished.title, finished.activeTime, finished.distance))
        assertEquals("Unavailable", recoveryScreen(Stopped.INTERRUPTED, 65.0, metres = null, false, emptyList()).distance)
    }
}
