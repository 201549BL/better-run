package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.nested
import com.betterrun.runepreview.json.number
import com.betterrun.runepreview.json.objects
import com.betterrun.runepreview.json.optional
import com.betterrun.runepreview.json.parseJson
import com.betterrun.runepreview.json.string
import java.io.File
import kotlin.math.abs
import kotlin.math.max
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class RunMetricsTests {
    private fun metrics(name: String) = RunMetrics(Fixtures.recording("$name.json"))

    private fun assertClose(expected: Double?, actual: Double?, what: String) {
        if (expected == null || actual == null) return assertEquals(expected, actual, what)
        assertTrue(abs(actual - expected) <= 1e-6 * max(1.0, abs(expected)), "$what: expected $expected, was $actual")
    }

    @Test fun `every shared recording gives the iPhone's numbers`() {
        val names = mutableListOf<String>()
        for (expected in Fixtures.index) {
            val name = expected.string("file")
            // Android never stores readings from the Health app. The codec's tests check that they're refused.
            if (name == "legacy-healthkit.json") continue
            names.add(name)
            val recording = Fixtures.recording(name)
            val metrics = RunMetrics(recording)
            expected.nested("summary") {
                assertClose(it.optional("activeSeconds", JsonObject::number), metrics.activeSeconds, "$name active")
                assertClose(it.optional("elapsedSeconds", JsonObject::number), metrics.elapsedSeconds, "$name elapsed")
                assertClose(it.optional("distanceMetres", JsonObject::number), metrics.metres, "$name distance")
                assertClose(
                    it.optional("secondsPerKilometre", JsonObject::number), secondsPerKilometre(metrics.metres, metrics.activeSeconds), "$name pace",
                )
            }
            expected.nested("heartRate") {
                assertClose(it.optional("averageBPM", JsonObject::number), metrics.heartRate?.average, "$name average")
                assertClose(it.optional("maximumBPM", JsonObject::number), metrics.heartRate?.maximum?.toDouble(), "$name maximum")
                assertClose(it.number("coveredActiveSeconds"), metrics.heartRate?.coveredSeconds ?: 0.0, "$name covered")
            }
            assertClose(expected.optional("stoppedSeconds", JsonObject::number), metrics.stoppedSeconds, "$name stopped")
            // The iPhone also has a split for time without any distance. Android shows no split then.
            val splits = expected.objects("splits") { it }.filter { it.string("kind") != "timeOnly" }
            assertEquals(splits.map { it.string("kind") }, metrics.splits.map { if (it.isWhole) "kilometre" else "partial" }, name)
            for ((split, actual) in splits.zip(metrics.splits)) {
                val what = "$name split ${actual.number}"
                assertClose(split.number("distanceMetres"), actual.metres, "$what distance")
                assertClose(split.number("activeSeconds"), actual.activeSeconds, "$what active")
                assertClose(
                    split.optional("secondsPerKilometre", JsonObject::number), secondsPerKilometre(actual.metres, actual.activeSeconds), "$what pace",
                )
            }
        }
        assertEquals(listOf("legacy-gps.json", "bluetooth-r10.json", "bluetooth-r11.json", "empty.json", "splits.json"), names)
    }

    @Test fun `a stop and a pause are not moving time, also in their split`() {
        val metrics = metrics("splits")
        assertClose(470.0, metrics.movingSeconds, "moving")
        assertClose(470 / 1.410001905, secondsPerKilometre(metrics.metres, metrics.movingSeconds), "pace")
        val moving = metrics.splits.map(metrics::movingSeconds)
        assertClose(333.33288, moving[0], "the first kilometre")
        assertClose(136.66712, moving[1], "the rest")
        assertClose(metrics.movingSeconds, moving.sum(), "together")
    }

    @Test fun `only a finished run has stopped time`() {
        val recording = Fixtures.recording("splits.json")
        for (state in RunState.entries) {
            val metrics = RunMetrics(recording.copy(run = recording.run.copy(state = state)))
            val isFinished = state == RunState.REVIEWING || state == RunState.SAVED
            assertEquals(if (isFinished) 60.0 else null, metrics.stoppedSeconds, state.tag)
            if (!isFinished) assertEquals(metrics.splits.map { it.activeSeconds }, metrics.splits.map(metrics::movingSeconds))
        }
    }

    @Test fun `the screen during a run adds up to the finished numbers`() {
        val withDistance = listOf("splits" to 1_410.0019, "bluetooth-r10" to 22.239016, "bluetooth-r11" to 22.239016)
        for ((name, metres) in withDistance) {
            val recording = Fixtures.recording("$name.json")
            val live = RunProgress()
            var before = 0.0
            for (interval in recording.run.intervals) {
                live.endStretch()
                val end = assertNotNull(interval.end)
                for (fix in recording.locations.filter { it.observedAt in interval.start..end }.sortedBy { it.observedAt }) {
                    live.add(fix, before + fix.observedAt - interval.start)
                }
                before += interval.seconds
            }
            val finished = RunMetrics(recording)
            assertClose(metres, live.metres, name)
            assertClose(finished.metres, live.metres, name)
            assertEquals(finished.path.route, live.route, name)
            val kilometres = finished.splits.filter { it.isWhole }
            assertEquals(kilometres.size, live.kilometres.size, name)
            for ((split, kilometre) in kilometres.zip(live.kilometres)) assertClose(split.activeSeconds, kilometre.seconds, name)
        }
    }

    @Test fun `a run continues from its saved readings after a crash`() {
        val finished = metrics("splits")
        val progress = RunProgress(finished.path)
        assertEquals(finished.metres, progress.metres)
        assertEquals(finished.path.route, progress.route)
        assertClose(410.0019, progress.metresInKilometre, "in this kilometre")
        // The next fix is somewhere else, and nothing is known about the way there.
        val last = Fixtures.recording("splits.json").locations.last()
        progress.add(last.copy(observedAt = last.observedAt + 5, latitude = last.latitude + 0.0001), 535.0)
        assertEquals(finished.metres, progress.metres)
        progress.add(last.copy(observedAt = last.observedAt + 10, latitude = last.latitude + 0.0002), 540.0)
        assertClose(1_410.001905 + 11.119508, progress.metres, "after the crash")
    }

    // ── Clocks ──

    private val run = RunRecord.started("run", "start", mark(0.0), 0, HeartRateChoice.GpsOnly)
    private fun mark(at: Double, epoch: String = "a") = Mark(at, 1_000 + at, epoch)
    private fun fix(at: Double, metres: Double, epoch: String = "a") =
        GpsFix("gps:$at:$metres", mark(at + 0.1, epoch), at, metres / 111_195.08, 0.0, 5.0)

    private fun metres(run: RunRecord, fixes: List<GpsFix>) = RunMetrics(Recording(run, fixes, emptyList(), emptyList(), emptyList())).metres
    private fun finished(at: Double) = assertNotNull(run.reviewed(mark(at), mark(0.0)))

    @Test fun `distance leaves out what the clocks can not place`() {
        val fixes = (0..30).map { fix(it.toDouble(), it * 3.0) }
        assertClose(90.0, metres(finished(30.0), fixes)?.let { Math.round(it * 1e3) / 1e3 }, "steady")

        // The wall clock went forward by three seconds, so the times don't say when anything happened.
        val jumped = assertNotNull(run.reviewed(Mark(33.0, 1_030.0, "a"), mark(0.0)))
        assertTrue(jumped.intervals.single().clockAmbiguous)
        assertNull(metres(jumped, fixes))

        // Half the readings came from another run of the app that claims the same time.
        assertNull(metres(finished(30.0), (0..30).map { fix(it.toDouble(), it * 3.0, epoch = if (it % 2 == 0) "a" else "b") }))
    }

    /** The iPhone's AndroidExportTests expects the same two numbers from this file. */
    @Test fun `an exported run gives the numbers the iPhone gives it`() {
        val metrics = RunMetrics(Fixtures.recording(parseJson(File("contract/android-export.json").readText()) as JsonObject))
        assertEquals(18.874, assertNotNull(metrics.movingSeconds), 0.0005)
        assertEquals(63.937, assertNotNull(metrics.metres), 0.0005)
    }

    @Test fun `any track gives the same distance during the run and afterwards`() {
        val random = Random(11)
        var jumps = 0
        repeat(300) {
            val live = RunProgress()
            var at = 0.0
            var metres = 0.0
            val fixes = List(400) {
                at += if (random.nextInt(25) == 0) random.nextDouble(10.0, 20.0) else random.nextDouble(0.5, 2.0)
                val isJump = random.nextInt(25) == 0
                if (isJump) jumps += 1
                metres += if (isJump) random.nextDouble(100.0, 900.0) else random.nextDouble(0.0, 6.0)
                fix(at, metres).copy(horizontalAccuracy = if (random.nextInt(25) == 0) 31.0 else 5.0)
            }
            for (fix in fixes) live.add(fix, fix.observedAt)
            val finished = RunMetrics(Recording(finished(at), fixes, emptyList(), emptyList(), emptyList()))
            assertClose(finished.metres, live.metres, "distance")
            assertEquals(finished.path.route, live.route)
            assertEquals(finished.splits.count { it.isWhole }, live.kilometres.size)
        }
        assertTrue(jumps > 1_000)
    }

    @Test fun `two positions at one moment contradict each other`() {
        val fixes = listOf(fix(1.0, 0.0), fix(2.0, 3.0), fix(3.0, 6.0))
        assertClose(6.0, metres(finished(10.0), fixes)?.let { Math.round(it * 1e3) / 1e3 }, "steady")
        assertNull(metres(finished(10.0), fixes + fix(2.0, 9.0)))
    }

    @Test fun `times that contradict each other give no splits or heart rate`() {
        val recording = Fixtures.recording("splits.json")
        val metrics = RunMetrics(recording.copy(run = recording.run.copy(activeSeconds = 531.0)))
        assertEquals(emptyList(), metrics.splits)
        assertNull(metrics.heartRate)
        assertNull(metrics.stoppedSeconds)
        assertEquals(531.0, metrics.movingSeconds)
        assertNull(RunMetrics(recording.copy(run = recording.run.copy(activeSeconds = -1.0))).movingSeconds)
    }

    @Test fun `no recording can stop the calculation`() {
        val random = Random(7)
        val original = Fixtures.recording("bluetooth-r11.json")
        fun off(value: Double) = when (random.nextInt(6)) {
            0 -> value + random.nextDouble(-20.0, 20.0)
            1 -> value + random.nextDouble(-1.0, 1.0) * 1e7
            else -> value
        }
        fun off(mark: Mark) = Mark(off(mark.utc), off(mark.uptime), if (random.nextInt(8) == 0) "other" else mark.epoch)
        repeat(2_000) {
            val run = original.run
            val metrics = RunMetrics(Recording(
                run.copy(
                    state = RunState.entries.random(random), activeSeconds = off(run.activeSeconds), checkpoint = off(run.checkpoint),
                    intervals = run.intervals.map { interval ->
                        ActiveInterval(off(interval.start), interval.end?.let(::off), off(interval.seconds), random.nextInt(8) == 0)
                    },
                ),
                original.locations.map { it.copy(delivered = off(it.delivered), observedAt = off(it.observedAt), latitude = off(it.latitude)) },
                original.heartRates.map { it.copy(delivered = off(it.delivered)) },
                original.events.map { it.copy(delivered = off(it.delivered)) }, original.checkpoints,
            ))
            val active = metrics.activeSeconds ?: 0.0
            assertTrue(metrics.elapsedSeconds >= 0)
            assertTrue((metrics.heartRate?.coveredSeconds ?: 0.0) <= active + 1e-6)
            assertTrue((metrics.stoppedSeconds ?: 0.0) <= active + 1e-6)
            if (metrics.splits.any { !it.isWhole }) assertClose(active, metrics.splits.sumOf { it.activeSeconds }, "splits")
        }
    }
}
