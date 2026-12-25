package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class RecorderTests {
    private val store = MemoryStore()
    private val clock = TestClock()
    private var recorder = Recorder(store, clock)
    private val belt = CaptureSource("bluetooth:a", "Belt", "a")
    private val run get() = assertNotNull(recorder.run)

    /** The app starts again, with only what was stored. */
    private fun relaunch() {
        clock.epoch += "'"
        recorder = Recorder(store, clock).apply { recover() }
    }

    /** One second of running north at three metres per second. */
    private fun second(accuracy: Double = 5.0) {
        clock.seconds += 1
        val now = clock.now()
        recorder.add(GpsFix("gps:${now.uptime}", now, now.utc, clock.seconds * 3 / 111_195.08, 0.0, accuracy), now.uptime)
        recorder.tick()
    }

    private fun packet(source: CaptureSource = belt) =
        recorder.add(HeartRatePacket("hr:${clock.seconds}", clock.now(), source, listOf(0, 120)))

    private fun start(heartRate: HeartRateChoice = HeartRateChoice.GpsOnly) {
        recorder.recover()
        recorder.start(heartRate, 3_600)
    }

    @Test fun `a run with a pause is saved with everything in it`() {
        start(HeartRateChoice.Belt(belt))
        packet()
        repeat(20) { second() }
        recorder.pause()
        repeat(5) { second() }
        clock.seconds += 0.5
        recorder.resume()
        repeat(10) { second() }
        packet(CaptureSource("bluetooth:b", "Another belt", "b"))
        recorder.review()
        recorder.save()

        val saved = assertNotNull(store.recording(run.id))
        assertEquals(RunState.SAVED, saved.run.state)
        assertEquals(30.0, saved.run.activeSeconds)
        assertEquals(35, saved.locations.size)
        assertEquals(1, saved.heartRates.size)
        assertEquals(with(EventKind) { listOf(RECORDING, PAUSE, RESUME, REVIEWING, SAVED) }, store.events(run.id))
        assertFalse(recorder.hasUnfinishedRun)
        // The screen showed the same distance as the finished run has.
        assertEquals(RunMetrics(saved).metres ?: 0.0, recorder.progress?.metres ?: -1.0, 1e-6)
    }

    @Test fun `the run reaches storage at least every two seconds`() {
        start()
        repeat(60) { clock.seconds += 1; recorder.tick() }
        val times = assertNotNull(store.recording(run.id)).checkpoints.map { it.at.uptime - 100 }
        assertEquals((0..60 step 2).map { it.toDouble() }, times)
        assertEquals(60.0, store.recording(run.id)?.run?.activeSeconds)
    }

    @Test fun `a killed run is found again and can continue`() {
        start()
        repeat(10) { second() }
        val id = run.id
        val generation = run.generation
        clock.seconds += 600
        relaunch()
        assertEquals(id to RunState.INTERRUPTED, run.id to run.state)
        assertEquals(10.0, recorder.activeSeconds)
        assertEquals(27.0, recorder.progress?.metres ?: 0.0, 1e-3)

        recorder.resume()
        assertTrue(run.generation != generation)
        repeat(10) { second() }
        assertEquals(20.0, recorder.activeSeconds)
        // The first fix after the gap has nothing to connect to.
        assertEquals(54.0, recorder.progress?.metres ?: 0.0, 1e-3)
    }

    @Test fun `a run cannot start before the app has looked for an unfinished one`() {
        start()
        repeat(3) { second() }
        val unfinished = run.id

        clock.epoch = "second launch"
        recorder = Recorder(store, clock)
        store.refuses = StorageFailure.UNAVAILABLE
        recorder.recover()
        assertFalse(recorder.hasRecovered)
        assertNotNull(recorder.storageNotice)
        assertFailsWith<StorageError> { recorder.start(HeartRateChoice.GpsOnly, 0) }
        assertNull(recorder.run)

        // Once the store answers, the run that was cut short comes first.
        store.refuses = null
        recorder.start(HeartRateChoice.GpsOnly, 0)
        assertEquals(unfinished to RunState.INTERRUPTED, run.id to run.state)
        assertEquals(listOf<RunState?>(RunState.INTERRUPTED), store.states())
        assertNull(recorder.storageNotice)
    }

    @Test fun `a tick looks again after the first look failed`() {
        store.refuses = StorageFailure.FULL
        recorder.recover()
        assertFalse(recorder.hasRecovered)
        store.refuses = null
        recorder.tick()
        assertTrue(recorder.hasRecovered)
    }

    @Test fun `an unfinished run is found behind a newer one`() {
        start()
        val first = run
        recorder.review()
        recorder.save()
        recorder.start(HeartRateChoice.GpsOnly, 0)
        recorder.review()
        store.commit(first.copy(state = RunState.REVIEWING), emptyList(), checkpoint = false)
        recorder.discard()
        assertEquals(first.id to RunState.REVIEWING, run.id to run.state)
    }

    @Test fun `a refused change has not happened`() {
        start()
        repeat(3) { second() }
        store.refuses = StorageFailure.FULL
        assertFailsWith<StorageError> { recorder.pause() }
        assertEquals(RunState.RECORDING, run.state)
        second()
        assertEquals(4.0, recorder.activeSeconds)
        assertFailsWith<StorageError> { recorder.review() }
        assertTrue(recorder.isListening)

        store.refuses = null
        recorder.review()
        for (change in listOf(recorder::save, recorder::discard)) {
            store.refuses = StorageFailure.FULL
            assertFailsWith<StorageError> { change() }
            assertEquals(RunState.REVIEWING, run.state)
        }
        store.refuses = null
        assertEquals(4, store.recording(run.id)?.locations?.size)
    }

    @Test fun `readings wait while storage refuses and are saved in order`() {
        start()
        second()
        store.refuses = StorageFailure.UNAVAILABLE
        repeat(5) { second() }
        assertTrue(recorder.canRetrySaving)
        assertEquals("This phone can’t save right now. Your run is still being recorded. Keep the app open while it tries again.", recorder.storageNotice)
        store.refuses = null
        assertEquals(1, store.recording(run.id)?.locations?.size)
        recorder.retrySaving()
        assertFalse(recorder.canRetrySaving)
        assertNull(recorder.storageNotice)
        assertEquals((1..6).map { 100.0 + it }, store.recording(run.id)?.locations?.map { it.delivered.uptime })
    }

    @Test fun `the sensors stop when no more readings can be held`() {
        start()
        store.refuses = StorageFailure.FULL
        repeat(1_000) { second() }
        assertFalse(recorder.isListening)
        assertTrue(recorder.isCapturing)
        store.refuses = null
        recorder.tick()
        assertTrue(recorder.isListening)
        assertEquals(1_000, store.recording(run.id)?.locations?.size)
        assertEquals(listOf(EventKind.RECORDING, EventKind.CAPTURE_STOPPED), store.events(run.id))
    }

    @Test fun `a run ends at its last reading when Android stops the sensors`() {
        start()
        repeat(5) { second() }
        store.refuses = StorageFailure.FULL
        second()
        clock.seconds += 30
        recorder.captureLost()
        assertEquals(RunState.INTERRUPTED, run.state)
        assertEquals(6.0, run.activeSeconds)
        assertEquals("This phone’s storage is full. The end of your run isn’t saved yet. Free some space and keep the app open.", recorder.storageNotice)
        store.refuses = null
        recorder.tick()
        assertEquals(listOf<RunState?>(RunState.INTERRUPTED), store.states())
        assertEquals(6, store.recording(run.id)?.locations?.size)
    }

    @Test fun `an unfinished run moves to the new database`() {
        start()
        repeat(3) { second() }
        store.startOver()
        recorder.storeStartedOver()
        assertEquals(listOf<RunState?>(RunState.RECORDING), store.states())
        recorder.review()
        recorder.save()
        store.startOver()
        recorder.storeStartedOver()
        assertEquals(emptyList(), store.states())
    }

    @Test fun `a late tap changes nothing`() {
        start()
        val first = run.id
        recorder.start(HeartRateChoice.GpsOnly, 0)
        assertEquals(first, run.id)
        recorder.resume(); recorder.save(); recorder.discard()
        assertEquals(RunState.RECORDING, run.state)
        recorder.review(); recorder.pause()
        assertEquals(RunState.REVIEWING, run.state)
        recorder.save(); recorder.discard(); recorder.resume(); recorder.review()
        assertEquals(RunState.SAVED, run.state)
        assertEquals(with(EventKind) { listOf(RECORDING, REVIEWING, SAVED) }, store.events(first))
    }

    @Test fun `readings from before the run and outside it are left out`() {
        start()
        val early = clock.now().let { GpsFix("gps:early", it, it.utc, 0.0, 0.0, 5.0) }
        recorder.add(early, measuredAt = 99.0)
        recorder.add(early.copy(observedAt = early.observedAt - 1), measuredAt = 100.0)
        packet()
        recorder.review()
        second()
        val recording = assertNotNull(store.recording(run.id))
        assertEquals(0 to 0, recording.locations.size to recording.heartRates.size)
    }

    @Test fun `distance is unknown when the saved readings cannot be read`() {
        start()
        repeat(5) { second() }
        val unreadable = object : RunStore by store {
            override fun recording(id: String) = throw StorageError(StorageFailure.UNAVAILABLE, Exception())
        }
        clock.epoch = "second launch"
        recorder = Recorder(unreadable, clock).apply { recover() }
        assertEquals(RunState.INTERRUPTED, run.state)
        assertNull(recorder.progress)
        recorder.resume()
        assertEquals(RunState.RECORDING, run.state)
        assertNull(recorder.progress)
    }
}
