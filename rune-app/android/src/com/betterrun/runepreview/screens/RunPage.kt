package com.betterrun.runepreview.screens

import com.betterrun.runepreview.recorder.HeartRateSummary
import com.betterrun.runepreview.recorder.Recording
import com.betterrun.runepreview.recorder.RunMetrics
import com.betterrun.runepreview.recorder.RunRecord
import com.betterrun.runepreview.recorder.RunState
import com.betterrun.runepreview.recorder.Split
import java.math.BigDecimal
import java.math.RoundingMode
import java.time.LocalDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.floor
import kotlin.math.round
import kotlin.math.roundToInt

/** A finished run in History. */
internal fun activity(recording: Recording): Activity {
    val numbers = Finished(RunMetrics(recording))
    return Activity(recording.run.id, date(recording.run), numbers.distance, numbers.pace, numbers.time, routePreview(numbers.metrics.path.route))
}

/** The page of a run that is saved or under review. */
internal fun finishedPage(recording: Recording): OpenRun {
    val numbers = Finished(RunMetrics(recording))
    val metrics = numbers.metrics
    val kind = if (recording.run.state == RunState.REVIEWING) OpenRun.Kind.REVIEW else OpenRun.Kind.SAVED
    return OpenRun(kind, Screen.Run(
        id = recording.run.id, title = "Outdoor run", date = date(recording.run), distance = numbers.distance, pace = numbers.pace,
        time = numbers.time, elapsedTime = duration(metrics.elapsedSeconds), route = coordinates(metrics.path.route),
        heartRate = heartRate(metrics.heartRate), splits = metrics.splits.map { split(it, metrics.movingSeconds(it)) },
        notices = listOfNotNull(HEART_RATE_GAPS.takeIf { hasHeartRateGaps(metrics) }), issue = null, actions = kind.actions,
    ))
}

/** What storage holds of an unfinished run so far, or null if there is none. [sensors] says how the sensors are doing. */
internal fun diagnosticsPage(recording: Recording?, sensors: List<String>): OpenRun {
    val metrics = recording?.let(::RunMetrics)
    val kind = OpenRun.Kind.DIAGNOSTICS
    return OpenRun(kind, Screen.Run(
        id = recording?.run?.id ?: "diagnostics", title = kind.title, date = recording?.let { date(it.run) },
        distance = distanceOrUnavailable(metrics?.metres), pace = paceOrUnavailable(metrics?.metres, metrics?.activeSeconds),
        time = Metric("Active time", duration(metrics?.activeSeconds ?: 0.0)), elapsedTime = duration(metrics?.elapsedSeconds ?: 0.0),
        route = coordinates(metrics?.path?.route.orEmpty()), heartRate = heartRate(metrics?.heartRate),
        splits = metrics?.splits.orEmpty().map { split(it, it.activeSeconds) },
        notices = sensors + recording?.let {
            listOf("${it.locations.size} committed GPS fixes", "${it.heartRates.size} committed heart-rate packets")
        }.orEmpty(),
        issue = null, actions = kind.actions,
    ))
}

/**
 * The iPhone shows a finished run from the record it shares, which has whole seconds and tenths of a metre. Pace
 * comes from those, so it does here too. Otherwise it could be a second off for the same run.
 */
private class Finished(val metrics: RunMetrics) {
    private val metres = metrics.metres?.let(::tenths)
    private val moving = metrics.movingSeconds?.let(::round)
    val distance = distanceOrUnavailable(metres)
    val pace = paceOrUnavailable(metres, moving ?: metrics.elapsedSeconds)
    val time = if (moving == null) Metric("Elapsed time", duration(metrics.elapsedSeconds)) else Metric("Moving time", duration(moving))
}

private fun tenths(metres: Double) = BigDecimal(metres).setScale(1, RoundingMode.HALF_EVEN).toDouble()

private fun split(split: Split, seconds: Double): Metric {
    val metres = tenths(split.metres)
    val label = if (split.isWhole) "${split.number} km" else distanceOrUnavailable(metres)
    return Metric(label, paceOrUnavailable(metres, seconds))
}

private fun heartRate(summary: HeartRateSummary?) = if (summary == null) emptyList() else listOf(
    Metric("Average", "${summary.average.roundToInt()} bpm"),
    Metric("Maximum", "${summary.maximum} bpm"),
    Metric("Coverage", duration(summary.coveredSeconds)),
)

private fun hasHeartRateGaps(metrics: RunMetrics): Boolean {
    val active = metrics.activeSeconds ?: return false
    return metrics.heartRate != null && metrics.heartRate.coveredSeconds < active
}

/** In the runner's local time when the run started. */
private fun date(run: RunRecord): String = DateTimeFormatter.ofPattern("MMMM d, yyyy · HH:mm", Locale.getDefault())
    .format(LocalDateTime.ofEpochSecond(floor(run.startedAt).toLong() + run.localOffsetSeconds, 0, ZoneOffset.UTC))

private const val HEART_RATE_GAPS = "Heart rate has gaps. The average uses covered active time."
