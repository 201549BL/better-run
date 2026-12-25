package com.betterrun.runepreview

import android.location.Location
import android.util.Base64
import com.betterrun.runepreview.recorder.ActiveInterval
import com.betterrun.runepreview.recorder.ActiveTime
import com.betterrun.runepreview.recorder.Fix
import com.betterrun.runepreview.recorder.RunProgress
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.SimpleTimeZone
import kotlin.math.roundToInt

internal fun duration(seconds: Double): String {
    val value = seconds.coerceAtLeast(0.0).toLong()
    return String.format(Locale.ROOT, "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
}

internal fun distance(metres: Double?) = metres?.let { String.format(Locale.ROOT, "%.2f km", it / 1000) } ?: "Unavailable"

internal fun pace(metres: Double?, seconds: Double): String {
    if (metres == null || metres < 100 || seconds <= 0) return "Unavailable"
    val value = (seconds * 1000 / metres).roundToInt()
    return String.format(Locale.ROOT, "%d:%02d /km", value / 60, value % 60)
}

internal fun runDate(run: Run): String = SimpleDateFormat("MMMM d, yyyy · HH:mm", Locale.getDefault()).apply {
    timeZone = SimpleTimeZone(run.body.getInt("localOffsetSeconds") * 1000, "Recorded offset")
}.format(Date((run.startedAt * 1000).toLong()))

internal fun action(kind: String, label: String, enabled: Boolean = true, style: String? = null) =
    json("kind" to kind, "label" to label, "enabled" to enabled, "style" to style)

internal fun runProgress(): RunProgress {
    val result = FloatArray(1)
    return RunProgress { from, to ->
        Location.distanceBetween(from.latitude, from.longitude, to.latitude, to.longitude, result)
        result[0].toDouble()
    }
}

internal class LocalRunMetrics(archive: JSONObject) {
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
    private val metres = progress.metres
    private val route = routeJson(progress.route)
    private val splits = JSONArray(progress.kilometres.map { metric("${it.number} km", duration(it.seconds)) })

    fun summary() = json(
        "id" to run.id, "date" to runDate(run), "distance" to distance(metres),
        "pace" to pace(metres, run.activeSeconds), "activeTime" to duration(run.activeSeconds), "route" to routeThumbnail(),
    )

    private fun routeThumbnail(): JSONArray = JSONArray().also { thumbnail ->
        val segmentCount = route.length().coerceAtMost(12)
        for (index in 0 until segmentCount) {
            val segment = route.getJSONArray(index * route.length() / segmentCount)
            val pointCount = segment.length().coerceAtMost(12)
            if (pointCount < 2) continue
            val points = JSONArray()
            for (point in 0 until pointCount) {
                points.put(segment.getJSONObject(point * (segment.length() - 1) / (pointCount - 1)))
            }
            thumbnail.put(points)
        }
    }

    fun detail(): JSONObject {
        val elapsed = (run.body.optDouble("endedAt", run.checkpoint.utc) - run.startedAt).coerceAtLeast(0.0)
        val hr = JSONArray()
        if (readings.isNotEmpty()) {
            hr.put(metric("Average reading", "${readings.average().roundToInt()} bpm"))
            hr.put(metric("Maximum", "${readings.max()} bpm"))
            hr.put(metric("Readings", "${readings.size}"))
        }
        val reviewing = run.state == "reviewing"
        val buttons = JSONArray()
        if (reviewing) {
            buttons.put(action("saveRun", "Save locally", style = "primary"))
            buttons.put(action("resumeRun", "Resume recording"))
            buttons.put(action("discardRun", "Discard run", style = "destructive"))
        } else {
            buttons.put(action("exportRun", "Share recording JSON"))
        }
        return summary().put("title", "Outdoor run").put("elapsedTime", duration(elapsed))
            .put("route", route).put("heartRate", hr).put("splits", splits).put("actions", buttons)
            .put("isReview", reviewing)
    }

    private fun metric(label: String, value: String) = json("label" to label, "value" to value)
    private fun objects(array: JSONArray) = (0 until array.length()).map(array::getJSONObject)
}
