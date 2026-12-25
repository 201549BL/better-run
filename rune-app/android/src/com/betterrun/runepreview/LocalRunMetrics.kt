package com.betterrun.runepreview

import android.location.Location
import android.util.Base64
import com.betterrun.runepreview.recorder.ActiveInterval
import com.betterrun.runepreview.recorder.ActiveTime
import com.betterrun.runepreview.recorder.Fix
import com.betterrun.runepreview.recorder.RunProgress
import com.betterrun.runepreview.screens.Activity
import com.betterrun.runepreview.screens.Metric
import com.betterrun.runepreview.screens.OpenRun
import com.betterrun.runepreview.screens.Screen
import com.betterrun.runepreview.screens.coordinates
import com.betterrun.runepreview.screens.distanceOrUnavailable
import com.betterrun.runepreview.screens.duration
import com.betterrun.runepreview.screens.paceOrUnavailable
import com.betterrun.runepreview.screens.routePreview
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.SimpleTimeZone
import kotlin.math.roundToInt

private fun runDate(run: Run): String = SimpleDateFormat("MMMM d, yyyy · HH:mm", Locale.getDefault()).apply {
    timeZone = SimpleTimeZone(run.body.getInt("localOffsetSeconds") * 1000, "Recorded offset")
}.format(Date((run.startedAt * 1000).toLong()))

internal fun runProgress(): RunProgress {
    val result = FloatArray(1)
    return RunProgress { from, to ->
        Location.distanceBetween(from.latitude, from.longitude, to.latitude, to.longitude, result)
        result[0].toDouble()
    }
}

internal class LocalRunMetrics(private val archive: JSONObject) {
    private val run = Run(archive.getJSONObject("run"))
    private val active = ActiveTime(objects(run.body.getJSONArray("intervals")).map {
        ActiveInterval(
            it.getDouble("start"), it.optDouble("end", run.checkpoint.utc), it.getDouble("seconds"), it.getBoolean("clockAmbiguous"),
        )
    })
    private val readings = objects(archive.getJSONArray("heartRates")).mapNotNull {
        val receipt = it.getJSONObject("delivered").getDouble("utc")
        if (active.at(receipt) == null) null else heartRate(Base64.decode(it.getJSONObject("evidence").getString("packet"), Base64.DEFAULT))
    }

    /** Resuming the run continues from this. */
    val progress = runProgress().apply {
        addSaved(objects(archive.getJSONArray("locations")).map {
            Fix(it.getDouble("latitude"), it.getDouble("longitude"), it.getDouble("horizontalAccuracy"), it.getDouble("observedAt"))
        }, active)
    }
    private val date = runDate(run)
    private val distance = distanceOrUnavailable(progress.metres)
    private val pace = paceOrUnavailable(progress.metres, run.activeSeconds)
    private val activeTime = duration(run.activeSeconds)

    fun activity() = Activity(run.id, date, distance, pace, activeTime, routePreview(progress.route))

    /** The page of a run that is saved or under review. */
    fun openRun() = openRun(if (run.state == "reviewing") OpenRun.Kind.REVIEW else OpenRun.Kind.SAVED, "Outdoor run", emptyList())

    /** What storage holds of the run so far. [sensors] says how the sensors are doing. */
    fun diagnostics(sensors: List<String>, issue: String?) = openRun(
        OpenRun.Kind.DIAGNOSTICS, OpenRun.Kind.DIAGNOSTICS.title,
        sensors + "${archive.getJSONArray("locations").length()} committed GPS fixes" +
            "${archive.getJSONArray("heartRates").length()} committed heart-rate packets" + listOfNotNull(issue),
    )

    private fun openRun(kind: OpenRun.Kind, title: String, notices: List<String>): OpenRun {
        val elapsed = run.body.optDouble("endedAt", run.checkpoint.utc) - run.startedAt
        return OpenRun(kind, Screen.Run(
            id = run.id, title = title, date = date, distance = distance, pace = pace, activeTime = activeTime,
            elapsedTime = duration(elapsed), route = coordinates(progress.route), heartRate = heartRate(),
            splits = progress.kilometres.map { Metric("${it.number} km", duration(it.seconds)) },
            notices = notices, issue = null, actions = kind.actions,
        ))
    }

    private fun heartRate() = if (readings.isEmpty()) emptyList() else listOf(
        Metric("Average reading", "${readings.average().roundToInt()} bpm"),
        Metric("Maximum", "${readings.max()} bpm"),
        Metric("Readings", "${readings.size}"),
    )

    private fun objects(array: JSONArray) = (0 until array.length()).map(array::getJSONObject)
}
