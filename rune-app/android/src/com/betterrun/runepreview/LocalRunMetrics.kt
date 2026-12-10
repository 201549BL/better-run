package com.betterrun.runepreview

import android.location.Location
import android.util.Base64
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

internal class LocalRunMetrics(archive: JSONObject) {
    private val run = Run(archive.getJSONObject("run"))
    private val intervals = objects(run.body.getJSONArray("intervals"))
    private val edgeDistance = FloatArray(1)
    private val route = JSONArray()
    private val splits = JSONArray()
    private val readings: List<Int>
    private var metres: Double? = null

    init {
        var splitElapsed = 0.0
        var total = 0.0
        var nextKilometre = 1000
        var lastFix: JSONObject? = null
        var lastInterval: JSONObject? = null
        var segment: JSONArray? = null
        for (fix in objects(archive.getJSONArray("locations")).sortedBy { it.getDouble("observedAt") }) {
            val time = fix.getDouble("observedAt")
            val interval = activeInterval(time)
            val good = fix.getDouble("horizontalAccuracy") in 0.0..30.0 && interval != null
            val previous = lastFix
            if (good && previous != null && interval === lastInterval) {
                val previousTime = previous.getDouble("observedAt")
                val dt = time - previousTime
                val edge = edge(previous, fix, dt)
                if (edge != null) {
                    val currentSegment = segment ?: JSONArray().also { it.put(point(previous)); route.put(it) }
                    currentSegment.put(point(fix))
                    segment = currentSegment
                    if (total + edge >= nextKilometre) {
                        val crossingTime = previousTime + dt * (nextKilometre - total) / edge
                        val crossing = activeTime(interval, crossingTime)
                        splits.put(metric("${nextKilometre / 1000} km", duration(crossing - splitElapsed)))
                        nextKilometre += 1000
                        splitElapsed = crossing
                    }
                    total += edge
                    metres = total
                } else segment = null
            } else segment = null
            lastFix = fix.takeIf { good }
            lastInterval = interval
        }
        readings = objects(archive.getJSONArray("heartRates")).mapNotNull {
            val receipt = it.getJSONObject("delivered").getDouble("utc")
            if (activeInterval(receipt) == null) null else heartRate(Base64.decode(it.getJSONObject("evidence").getString("packet"), Base64.DEFAULT))
        }
    }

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

    private fun activeInterval(at: Double) = intervals.singleOrNull {
        at >= it.getDouble("start") && at <= it.optDouble("end", run.checkpoint.utc)
    }?.takeUnless { it.getBoolean("clockAmbiguous") }

    private fun activeTime(interval: JSONObject, at: Double): Double {
        val offset = intervals.takeWhile { it !== interval }.sumOf { it.getDouble("seconds") }
        val start = interval.getDouble("start")
        val span = interval.optDouble("end", run.checkpoint.utc) - start
        if (span <= 0) return offset
        return offset + (at - start) / span * interval.getDouble("seconds")
    }

    private fun edge(previous: JSONObject, current: JSONObject, duration: Double): Double? {
        if (duration <= 0 || duration > 15.0) return null
        Location.distanceBetween(previous.getDouble("latitude"), previous.getDouble("longitude"),
            current.getDouble("latitude"), current.getDouble("longitude"), edgeDistance)
        val value = edgeDistance[0].toDouble()
        return value.takeIf { it.isFinite() && it <= duration * 12.0 }
    }

    private fun point(fix: JSONObject) = json("lat" to fix.getDouble("latitude"), "lon" to fix.getDouble("longitude"))
    private fun metric(label: String, value: String) = json("label" to label, "value" to value)
    private fun objects(array: JSONArray) = (0 until array.length()).map(array::getJSONObject)
}
