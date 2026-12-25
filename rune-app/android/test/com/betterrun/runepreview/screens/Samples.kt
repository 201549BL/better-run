package com.betterrun.runepreview.screens

import com.betterrun.runepreview.recorder.Fix
import com.betterrun.runepreview.recorder.RunProgress
import java.io.File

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
        listOf("The recording action could not finish."),
    )
    val recovery = Screen.Recovery(
        Stopped.INTERRUPTED.title, "0:08:41", "1.62 km", listOf("This phone’s storage is full. Free some space, then try again."),
        Stopped.INTERRUPTED.actions,
    )
    val history = Screen.History(
        issue = "One run on this phone couldn’t be read. It hasn’t been deleted.",
        note = "Some older recordings are in a damaged file that Better Run can’t open. The file is still on this phone.",
        runs = listOf(
            Activity(THIRD, "December 25, 2026 · 08:15", "2.60 km", "5:08 /km", "0:13:20", route),
            Activity(FIRST, "December 23, 2026 · 17:40", "Unavailable", "Unavailable", "0:00:20", emptyList()),
        ),
    )
    val review = OpenRun(OpenRun.Kind.REVIEW, Screen.Run(
        id = FIRST, title = "Outdoor run", date = "December 23, 2026 · 17:40", distance = "Unavailable", pace = "Unavailable",
        activeTime = "0:00:20", elapsedTime = "0:00:20", route = emptyList(), heartRate = emptyList(), splits = emptyList(),
        notices = emptyList(), issue = "This phone can’t save right now. Try again.", actions = OpenRun.Kind.REVIEW.actions,
    ))
    val saved = OpenRun(OpenRun.Kind.SAVED, Screen.Run(
        id = THIRD, title = "Outdoor run", date = "December 25, 2026 · 08:15", distance = "2.60 km", pace = "5:08 /km",
        activeTime = "0:13:20", elapsedTime = "0:14:05", route = route,
        heartRate = listOf(Metric("Average", "148 bpm"), Metric("Maximum", "171 bpm"), Metric("Coverage", "0:12:58")),
        splits = listOf(Metric("1 km", "5:13 /km"), Metric("2 km", "5:07 /km"), Metric("0.60 km", "4:59 /km")),
        notices = listOf("Heart rate has gaps. The average uses covered active time."), issue = null,
        actions = OpenRun.Kind.SAVED.actions,
    ))
    val diagnostics = OpenRun(OpenRun.Kind.DIAGNOSTICS, review.screen.copy(
        title = OpenRun.Kind.DIAGNOSTICS.title, issue = null, actions = OpenRun.Kind.DIAGNOSTICS.actions,
    ))

    /** 2.6 km in 800 seconds, with the kilometres at 5:13, 5:07 and 4:59 per km. Latitude stands in for metres. */
    fun progress() = RunProgress { from, to -> to.latitude - from.latitude }.apply {
        val seconds = listOf(0.0, 313.3, 620.6, 800.0)
        val metres = listOf(0.0, 1_000.0, 2_000.0, 2_600.0)
        add(Fix(0.0, 0.0, 5.0, 0.0), 0.0)
        for (part in 1..3) for (step in 1..40) {
            val at = seconds[part - 1] + (seconds[part] - seconds[part - 1]) * step / 40
            add(Fix(metres[part - 1] + (metres[part] - metres[part - 1]) * step / 40, 0.0, 5.0, at), at)
        }
    }
}
