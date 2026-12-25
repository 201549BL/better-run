package com.betterrun.runepreview.screens

import com.betterrun.runepreview.Test
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.parseJson
import com.betterrun.runepreview.recorder.DamagedRecordings
import com.betterrun.runepreview.recorder.Fixtures
import com.betterrun.runepreview.recorder.HeartRateChoice
import com.betterrun.runepreview.recorder.MemoryStore
import com.betterrun.runepreview.recorder.Recorder
import com.betterrun.runepreview.recorder.RunState
import com.betterrun.runepreview.recorder.StorageFailure
import com.betterrun.runepreview.recorder.TestClock
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class RunModelTests {
    private val store = MemoryStore()
    private val clock = TestClock()
    private var recorder = Recorder(store, clock)
    private var model = RunModel(recorder, store).apply { launch() }
    private val sensors = Sensors(GpsState.READY, gpsFailed = false, accuracyMetres = 5, location = null, Samples.noBelt)
    private val content get() = model.content(sensors)
    private val record get() = content.recorder as Screen.Record
    private val run get() = assertNotNull(recorder.run)

    private fun start() = model.start(HeartRateChoice.GpsOnly, 0)
    private fun review() { start(); clock.seconds += 20; model.review() }
    private fun press(command: Command, run: String? = null) = model.begins(Action.Press(command, run))

    /** Everything the recorder does by itself, with a store that works again. */
    private fun recorderGoesOn() {
        store.refuses = null
        repeat(3) { clock.seconds += 1; model.tick() }
    }

    @Test fun `a run that did not start says so until the runner does something else`() {
        store.refuses = StorageFailure.FULL
        press(Command.START_WITHOUT_HEART_RATE)
        start()
        val message = "The run didn’t start. This phone’s storage is full. Free some space, then try again."
        assertEquals(message, record.alert)
        assertEquals(emptyList(), record.notices)
        assertEquals(RecordState.READY, record.state)
        recorderGoesOn()
        assertEquals(message, record.alert)
        press(Command.START_WITHOUT_HEART_RATE)
        start()
        assertNull(record.alert)
        assertEquals(RecordState.RECORDING, record.state)
    }

    @Test fun `a run that was not saved or discarded says so on its page`() {
        review()
        val id = run.id
        val failures = listOf(
            Triple(Command.SAVE, model::save, "The run isn’t saved yet."),
            Triple(Command.DISCARD, model::discard, "The run isn’t discarded."),
        )
        for ((command, action, problem) in failures) {
            store.refuses = StorageFailure.UNAVAILABLE
            assertTrue(press(command, id))
            action()
            val message = "$problem This phone couldn’t read or write Better Run’s recordings. Try again."
            assertEquals(message, content.openRun?.screen?.issue)
            recorderGoesOn()
            assertEquals(message, content.openRun?.screen?.issue)
            assertEquals(RunState.REVIEWING, run.state)
        }
        assertTrue(press(Command.SAVE, id))
        model.save()
        assertNull(content.openRun)
        assertEquals(listOf(id), content.history.runs.map { it.id })
    }

    @Test fun `a resume that failed is shown on the review`() {
        review()
        press(Command.RESUME, run.id)
        model.failed(Attempt.RESUME, Reason.BACKGROUND_REFUSED)
        assertEquals("The run didn’t continue. Android didn’t let Better Run record in the background. Try again.", content.openRun?.screen?.issue)
        assertTrue((content.recorder as Screen.Recovery).notices.isEmpty())
        press(Command.RESUME, run.id)
        model.resume()
        assertNull(content.openRun)
        assertNull(record.alert)
    }

    @Test fun `a pause that failed is shown with what storage means for the run`() {
        start()
        store.refuses = StorageFailure.FULL
        press(Command.PAUSE)
        model.pause()
        assertEquals(RecordState.RECORDING, record.state)
        assertEquals("The run isn’t paused. This phone’s storage is full. Free some space, then try again.", record.alert)
        press(Command.PAUSE)
        assertNotNull(record.alert)
        store.refuses = null
        model.pause()
        assertNull(record.alert)
        assertEquals(RecordState.PAUSED, record.state)
    }

    @Test fun `a run that cannot be opened is explained in History`() {
        review()
        model.save()
        val id = run.id
        model.show(Tab.HISTORY)
        store.rewrite(id) { it.replace("\"saved\"", "\"archived\"") }
        model.openRun(id)
        assertNull(content.openRun)
        assertEquals("Better Run couldn’t load this run’s details. This version of Better Run can’t read it. It hasn’t been deleted.", content.history.issue)
        assertNull(record.alert)

        model.begins(Action.RefreshHistory)
        model.refreshHistory()
        assertEquals("One run on this phone couldn’t be read. It hasn’t been deleted.", content.history.issue)
        model.openRun("gone")
        assertEquals("Better Run couldn’t load this run’s details. This recording is no longer on this phone.", content.history.issue)
        model.show(Tab.RECORD)
        model.show(Tab.HISTORY)
        assertEquals("One run on this phone couldn’t be read. It hasn’t been deleted.", content.history.issue)

        store.rewrite(id) { it.replace("\"archived\"", "\"saved\"") }
        model.openRun(id)
        assertEquals(OpenRun.Kind.SAVED, content.openRun?.kind)
    }

    @Test fun `Start waits until the recordings can be opened`() {
        review()
        val id = run.id
        store.refuses = StorageFailure.UNAVAILABLE
        recorder = Recorder(store, clock)
        model = RunModel(recorder, store).apply { launch() }
        assertFalse(record.controls.single().enabled)
        assertEquals("Better Run can’t open the runs on this phone yet. It keeps trying. If storage is full, free some space.", record.alert)
        assertEquals("Better Run couldn’t read the runs on this phone. Try again.", content.history.issue)
        start()
        assertNull(recorder.run)

        // The next tick finds the run that was under review, and opens it.
        store.refuses = null
        model.tick()
        assertEquals(id, content.openRun?.screen?.id)
        assertNull(content.history.issue)
    }

    @Test fun `a press on a page that is gone is not carried out`() {
        review()
        assertFalse(press(Command.SAVE, "another run"))
        assertTrue(press(Command.SAVE, run.id))
        model.save()
        assertFalse(press(Command.DISCARD, run.id))
    }

    @Test fun `a new database keeps the run under review and says what happened`() {
        review()
        store.startOver()
        model.recordingsDamaged()
        model.storeStartedOver()
        assertEquals(run.id, content.openRun?.screen?.id)
        assertEquals(DamagedRecordings.NOTICE, content.openRun?.screen?.issue)
        assertEquals(DamagedRecordings.HISTORY_NOTE, content.history.note)
        model.save()
        assertEquals(DamagedRecordings.NOTICE, record.alert)
        start()
        assertNull(record.alert)
    }

    @Test fun `GPS that will not turn on is a notice`() {
        val broken = model.content(sensors.copy(gpsFailed = true)).recorder as Screen.Record
        assertEquals(listOf("This phone can’t find its position right now. Better Run keeps trying."), broken.notices)
    }

    @Test fun `an export is the whole recording`() {
        review()
        model.save()
        val export = assertNotNull(model.export(run.id))
        assertEquals("better-run-${run.id}.json", export.name)
        assertEquals(store.recording(run.id), Fixtures.recording(parseJson(export.text) as JsonObject))
        store.refuses = StorageFailure.UNAVAILABLE
        model.openRun(run.id)
        assertNull(model.export(run.id))
    }
}
