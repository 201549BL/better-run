package com.betterrun.runepreview.screens

import com.betterrun.runepreview.recorder.ActiveInterval
import com.betterrun.runepreview.recorder.CaptureSource
import com.betterrun.runepreview.recorder.GpsFix
import com.betterrun.runepreview.recorder.HeartRateChoice
import com.betterrun.runepreview.recorder.HeartRatePacket
import com.betterrun.runepreview.recorder.Mark
import com.betterrun.runepreview.recorder.Recording
import com.betterrun.runepreview.recorder.RoutePoint
import com.betterrun.runepreview.recorder.RunMetrics
import com.betterrun.runepreview.recorder.RunProgress
import com.betterrun.runepreview.recorder.RunRecord
import com.betterrun.runepreview.recorder.RunState
import com.betterrun.runepreview.recorder.metresBetween
import java.io.File
import java.time.Instant

/** The samples that `rune-app/src/tests.rs` also reads. */
internal object Samples {
    private val folder = File("contract")
    val names get() = folder.list().orEmpty().filter { it.startsWith("android-") }.map { it.removeSuffix(".json") }.toSet()
    fun text(name: String) = File(folder, "$name.json").readText()

    const val FIRST = "00000000-0000-4000-8000-000000000001"
    const val THIRD = "00000000-0000-4000-8000-000000000003"
    const val STORAGE_FULL = "This phone’s storage is full. Your run is still being recorded. Free some space and keep the app open."

    private val route = listOf(
        listOf(Coordinate(59.9139, 10.7522), Coordinate(59.9171, 10.7561), Coordinate(59.9204, 10.7533)),
        listOf(Coordinate(59.9212, 10.7498), Coordinate(59.9183, 10.7465)),
    )
    val noBelt = BeltState(name = null, ready = false, beatsPerMinute = null, issue = null, nearby = emptyList())
    val chestBelt = BeltState("Chest belt", ready = true, beatsPerMinute = 151, issue = null, nearby = emptyList())

    val ready = readyScreen(
        GpsState.NO_PERMISSION, accuracyMetres = null, noBelt.copy(nearby = listOf(NearbyBelt("C8:9A:01:23:45:67", "Chest belt"))),
        canStart = true, alert = null, notices = emptyList(),
    )
    val recording = runningScreen(
        paused = false, activeSeconds = 800.0, progress = progress(), GpsState.READY, accuracyMetres = 6,
        chestBelt.copy(issue = "The belt’s signal was lost."), canRetrySave = true, STORAGE_FULL,
        listOf("The run isn’t paused. This phone’s storage is full. Free some space, then try again."),
    )
    val recovery = recoveryScreen(
        Stopped.INTERRUPTED, activeSeconds = 521.0, metres = 1_620.0, canRetrySave = true,
        listOf("This phone’s storage is full. Free some space, then try again."),
    )

    val history = Screen.History(
        issue = "One run on this phone couldn’t be read. It hasn’t been deleted.",
        note = "Some older recordings are in a damaged file that Better Run can’t open. The file is still on this phone.",
        runs = listOf(activity(run()).copy(route = route), activity(withoutDistance())),
    )
    val review = finishedPage(withoutDistance().let { it.copy(run = it.run.copy(state = RunState.REVIEWING)) })
        .let { it.copy(screen = it.screen.copy(issue = "This phone can’t save right now. Try again.")) }
    val saved = finishedPage(run()).let { it.copy(screen = it.screen.copy(route = route)) }
    val diagnostics = OpenRun(OpenRun.Kind.DIAGNOSTICS, review.screen.copy(
        title = OpenRun.Kind.DIAGNOSTICS.title, issue = null, actions = OpenRun.Kind.DIAGNOSTICS.actions,
    ))

    /**
     * 2.6 km in 800 seconds, with the kilometres at 5:13, 5:07 and 4:59 per km, and a pause of 45 seconds. The belt
     * connects after 22 seconds. Every number in the samples comes from this, but not their route.
     */
    fun run(): Recording {
        val belt = CaptureSource("bluetooth:a", "Chest belt", "a")
        val start = Instant.parse("2026-12-25T07:15:00Z").epochSecond.toDouble()
        fun mark(active: Int, isResumed: Boolean) =
            (active + if (isResumed) 45 else 0).let { Mark(start + it, 1_000.0 + it, "a") }
        val seconds = (0..500).map { it to mark(it, isResumed = false) } + (500..800).map { it to mark(it, isResumed = true) }
        val oneDegree = metresBetween(RoutePoint(0.0, 0.0), RoutePoint(1.0, 0.0))
        return finished(
            THIRD, start, HeartRateChoice.Belt(belt), listOf(500.0 to 0.0, 300.0 to 545.0),
            locations = seconds.map { (active, at) ->
                GpsFix("gps:${at.uptime}", at, at.utc, 59.9139 + metresAfter(active.toDouble()) / oneDegree, 10.7522, 5.0)
            },
            heartRates = seconds.filter { it.first >= 22 && it.second.utc != start + 500 }.map { (active, at) ->
                HeartRatePacket("hr:${at.uptime}", at, belt, listOf(0, (if (active in 700..731) 171 else 147).toByte()))
            },
        )
    }

    private fun metresAfter(active: Double) = when {
        active < 313.3 -> active / 313.3 * 1_000
        active < 620.6 -> 1_000 + (active - 313.3) / 307.3 * 1_000
        else -> 2_000 + (active - 620.6) / 179.4 * 600
    }

    private fun withoutDistance() = finished(
        FIRST, Instant.parse("2026-12-23T16:40:00Z").epochSecond.toDouble(), HeartRateChoice.GpsOnly, listOf(20.0 to 0.0),
        locations = emptyList(), heartRates = emptyList(),
    )

    /** Each stretch is how long it lasted and when it began, both in seconds. */
    private fun finished(
        id: String, start: Double, heartRate: HeartRateChoice, stretches: List<Pair<Double, Double>>, locations: List<GpsFix>,
        heartRates: List<HeartRatePacket>,
    ): Recording {
        val end = stretches.last().let { (seconds, from) -> from + seconds }
        val intervals = stretches.map { (seconds, from) -> ActiveInterval(start + from, start + from + seconds, seconds, false) }
        val run = RunRecord.started(id, "first", Mark(start, 1_000.0, "a"), 3_600, heartRate).copy(
            state = RunState.SAVED, endedAt = start + end, activeSeconds = intervals.sumOf { it.seconds }, intervals = intervals,
            checkpoint = Mark(start + end, 1_000.0 + end, "a"),
        )
        return Recording(run, locations, heartRates, emptyList(), emptyList())
    }

    fun progress() = RunProgress(RunMetrics(run()).path)
}
