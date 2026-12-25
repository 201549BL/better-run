package com.betterrun.runepreview.screens

import com.betterrun.runepreview.json.JsonArray
import com.betterrun.runepreview.json.JsonBoolean
import com.betterrun.runepreview.json.JsonNumber
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.JsonString
import com.betterrun.runepreview.json.JsonValue

/**
 * What this app asks Rune to draw. `rune-app/src/model.rs` reads the same JSON and refuses a missing or unknown
 * field. The samples in `rune-app/contract` are checked on both sides.
 */
internal sealed interface Screen {
    fun json(): JsonObject

    /** The Record tab shows one of these two. */
    sealed interface Recorder : Screen

    /** Before and during a run. Android's map is behind it. */
    data class Record(
        val state: RecordState,
        val activeTime: String,
        /** Kilometres, without the unit. Null when it isn't known, which isn't the same as zero. */
        val distance: String?,
        /** Minutes per kilometre, without the unit. */
        val pace: String?,
        /** The pace of the kilometre the runner is on. */
        val splitPace: String?,
        val splits: List<Metric>,
        val gps: Gps,
        val belt: Belt,
        /** Shown even when the drawer is closed, because the runner may need to act. */
        val alert: String?,
        val notices: List<String>,
        /** The big buttons. */
        val controls: List<Button>,
        /** Shown at the end of the drawer. */
        val more: List<Button>,
    ) : Recorder {
        override fun json() = JsonObject(
            "screen" to text("record"), "state" to text(state.key), "activeTime" to text(activeTime),
            "distance" to text(distance), "pace" to text(pace), "splitPace" to text(splitPace),
            "splits" to list(splits, Metric::json), "gps" to gps.json(), "belt" to belt.json(), "alert" to text(alert),
            "notices" to list(notices, ::JsonString), "controls" to list(controls, Button::json), "more" to list(more, Button::json),
        )
    }

    /** A run that stopped before it was saved. */
    data class Recovery(
        val title: String,
        val activeTime: String,
        val distance: String,
        val notices: List<String>,
        val actions: List<Button>,
    ) : Recorder {
        override fun json() = JsonObject(
            "screen" to text("recovery"), "title" to text(title), "activeTime" to text(activeTime), "distance" to text(distance),
            "notices" to list(notices, ::JsonString), "actions" to list(actions, Button::json),
        )
    }

    data class History(
        /** Why some runs are missing. Trying again may help. */
        val issue: String?,
        /** Something to know about older runs that trying again can't change. */
        val note: String?,
        val runs: List<Activity>,
    ) : Screen {
        override fun json() = JsonObject(
            "screen" to text("history"), "issue" to text(issue), "note" to text(note), "runs" to list(runs, Activity::json),
        )
    }

    data class Account(val note: String) : Screen {
        override fun json() = JsonObject("screen" to text("account"), "note" to text(note))
    }

    /** A saved run, a review, or what's recorded so far. */
    data class Run(
        val id: String,
        val title: String,
        val date: String?,
        val distance: String,
        val pace: String,
        /** Moving time once the run is finished, and active time until then. */
        val time: Metric,
        val elapsedTime: String,
        val route: List<List<Coordinate>>,
        val heartRate: List<Metric>,
        val splits: List<Metric>,
        val notices: List<String>,
        val issue: String?,
        val actions: List<Button>,
    ) : Screen {
        override fun json() = JsonObject(
            "screen" to text("run"), "id" to text(id), "title" to text(title), "date" to text(date), "distance" to text(distance),
            "pace" to text(pace), "time" to time.json(), "elapsedTime" to text(elapsedTime), "route" to route(route),
            "heartRate" to list(heartRate, Metric::json), "splits" to list(splits, Metric::json),
            "notices" to list(notices, ::JsonString), "issue" to text(issue), "actions" to list(actions, Button::json),
        )
    }
}

internal enum class RecordState(val key: String) { READY("ready"), RECORDING("recording"), PAUSED("paused") }

internal data class Gps(val status: String, val accuracy: String?, val action: Button?) {
    fun json() = JsonObject("status" to text(status), "accuracy" to text(accuracy), "action" to action?.json())
}

internal data class Belt(
    val status: String,
    val heartRate: String?,
    val issue: String?,
    val nearby: List<NearbyBelt>,
    val actions: List<Button>,
) {
    fun json() = JsonObject(
        "status" to text(status), "heartRate" to text(heartRate), "issue" to text(issue),
        "nearby" to list(nearby, NearbyBelt::json), "actions" to list(actions, Button::json),
    )
}

internal data class NearbyBelt(val id: String, val name: String) {
    fun json() = JsonObject("id" to text(id), "name" to text(name))
}

internal data class Activity(
    val id: String,
    val date: String,
    val distance: String,
    val pace: String,
    val time: Metric,
    val route: List<List<Coordinate>>,
) {
    fun json() = JsonObject(
        "id" to text(id), "date" to text(date), "distance" to text(distance), "pace" to text(pace),
        "time" to time.json(), "route" to route(route),
    )
}

internal data class Coordinate(val latitude: Double, val longitude: Double) {
    fun json() = JsonObject("lat" to JsonNumber(latitude), "lon" to JsonNumber(longitude))
}

internal data class Metric(val label: String, val value: String) {
    fun json() = JsonObject("label" to text(label), "value" to text(value))
}

internal data class Button(
    val command: Command,
    val label: String,
    val enabled: Boolean = true,
    val style: Style = Style.SECONDARY,
) {
    fun json() = JsonObject(
        "command" to text(command.key), "label" to text(label), "enabled" to JsonBoolean(enabled), "style" to text(style.key),
    )
}

internal enum class Style(val key: String) { PRIMARY("primary"), SECONDARY("secondary"), DESTRUCTIVE("destructive") }

private fun text(value: String): JsonString = JsonString(value)

@JvmName("textOrNull")
private fun text(value: String?): JsonString? = value?.let(::JsonString)
private fun <T> list(items: List<T>, json: (T) -> JsonValue) = JsonArray(items.map(json))
private fun route(stretches: List<List<Coordinate>>) = list(stretches) { list(it, Coordinate::json) }
