package com.betterrun.runepreview.screens

import com.betterrun.runepreview.recorder.RunProgress

internal enum class GpsState(val status: String) {
    NO_PERMISSION("Precise location permission is needed"),
    OFF("Turn on device location"),
    SEARCHING("Looking for GPS"),
    READY("GPS ready"),
}

/** The belt the runner chose, if any, and the ones a search found. */
internal data class BeltState(
    val name: String?,
    /** A reading arrived in the last few seconds. */
    val ready: Boolean,
    val beatsPerMinute: Int?,
    val issue: String?,
    val nearby: List<NearbyBelt>,
)

/** Why the run isn't being recorded any more. */
internal enum class Stopped(val title: String, val actions: List<Button>) {
    INTERRUPTED("Recording interrupted", listOf(
        Button(Command.RESUME, "Resume recording"),
        Button(Command.REVIEW, "Review and save", style = Style.PRIMARY),
        Button(Command.DISCARD, "Discard run", style = Style.DESTRUCTIVE),
    )),
    FINISHED("Ready to review", listOf(Button(Command.REVIEW, "Review run", style = Style.PRIMARY))),
}

private val RETRY_SAVE = Button(Command.RETRY_SAVE, "Retry saving samples")
private val DIAGNOSTICS = Button(Command.SHOW_DIAGNOSTICS, "Recording diagnostics")

/** [canStart] is false while the app is still looking for a run that was never finished. */
internal fun readyScreen(
    gps: GpsState,
    accuracyMetres: Int?,
    belt: BeltState,
    canStart: Boolean,
    alert: String?,
    notices: List<String>,
): Screen.Record {
    val enabled = canStart && gps == GpsState.READY
    val start = if (belt.name != null && belt.ready) Button(Command.START, "Start", enabled, Style.PRIMARY)
    else Button(Command.START_WITHOUT_HEART_RATE, "Start without heart rate", enabled, Style.PRIMARY)
    val gpsAction = when (gps) {
        GpsState.NO_PERMISSION -> Button(Command.FIND_GPS, "Allow location", style = Style.PRIMARY)
        GpsState.OFF -> Button(Command.FIND_GPS, "Turn on location", style = Style.PRIMARY)
        GpsState.SEARCHING, GpsState.READY -> null
    }
    val beltActions = listOfNotNull(
        Button(Command.FIND_BELTS, "Find heart-rate belts", style = Style.PRIMARY),
        belt.name?.let { Button(Command.FORGET_BELT, "Forget belt") },
    )
    return Screen.Record(
        RecordState.READY, activeTime = duration(0.0), distance = kilometres(0.0), pace = null, splitPace = null, splits = emptyList(),
        gps = gps(gps, accuracyMetres, gpsAction),
        belt = belt(belt, belt.name ?: "Wear your belt in open connection mode.", belt.nearby, beltActions),
        alert = alert, notices = notices, controls = listOf(start), more = listOf(DIAGNOSTICS),
    )
}

/** [progress] is null when the distance so far isn't known. */
internal fun runningScreen(
    paused: Boolean,
    activeSeconds: Double,
    progress: RunProgress?,
    gps: GpsState,
    accuracyMetres: Int?,
    belt: BeltState,
    canRetrySave: Boolean,
    alert: String?,
    notices: List<String>,
) = Screen.Record(
    if (paused) RecordState.PAUSED else RecordState.RECORDING,
    activeTime = duration(activeSeconds),
    distance = kilometres(progress?.metres),
    pace = pace(progress?.metres, activeSeconds),
    splitPace = progress?.let { splitPace(it, activeSeconds) },
    splits = progress?.let { latestSplits(it, activeSeconds) }.orEmpty(),
    gps = gps(gps, accuracyMetres, action = null),
    belt = belt(belt, belt.name ?: "GPS only", nearby = emptyList(), actions = emptyList()),
    alert = alert,
    notices = notices,
    controls = listOf(
        if (paused) Button(Command.RESUME, "Resume", style = Style.PRIMARY) else Button(Command.PAUSE, "Pause", style = Style.PRIMARY),
        Button(Command.REVIEW, "Finish"),
    ),
    more = listOfNotNull(RETRY_SAVE.takeIf { canRetrySave }, DIAGNOSTICS),
)

internal fun recoveryScreen(
    stopped: Stopped,
    activeSeconds: Double,
    metres: Double?,
    canRetrySave: Boolean,
    notices: List<String>,
) = Screen.Recovery(
    title = stopped.title,
    activeTime = duration(activeSeconds),
    distance = distanceOrUnavailable(metres),
    notices = notices,
    actions = stopped.actions +
        listOfNotNull(RETRY_SAVE.takeIf { canRetrySave }, DIAGNOSTICS.takeIf { stopped == Stopped.INTERRUPTED }),
)

private fun gps(state: GpsState, accuracyMetres: Int?, action: Button?) =
    Gps(state.status, accuracyMetres?.takeIf { state == GpsState.READY }?.let { "$it m" }, action)

private fun belt(state: BeltState, status: String, nearby: List<NearbyBelt>, actions: List<Button>) =
    Belt(status, state.beatsPerMinute?.takeIf { state.ready }?.let { "$it bpm" }, state.issue, nearby, actions)

private fun splitPace(progress: RunProgress, activeSeconds: Double) =
    pace(progress.metresInKilometre, activeSeconds - progress.kilometreStarted)

/** The last three kilometres, including the one being run. */
private fun latestSplits(progress: RunProgress, activeSeconds: Double): List<Metric> {
    val completed = progress.kilometres.map { split(it.number, pace(1_000.0, it.seconds)) }
    if (progress.metresInKilometre <= 0.0) return completed.takeLast(3)
    return completed.takeLast(2) + split(completed.size + 1, splitPace(progress, activeSeconds))
}

/** Three of these share one row, so there is no room for a word. */
private fun split(ordinal: Int, pace: String?) = Metric("Kilometre $ordinal", pace?.let { "$it /km" } ?: "–:––")
