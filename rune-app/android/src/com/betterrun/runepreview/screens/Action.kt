package com.betterrun.runepreview.screens

import com.betterrun.runepreview.json.JsonArray
import com.betterrun.runepreview.json.JsonError
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.JsonValue
import com.betterrun.runepreview.json.allowOnly
import com.betterrun.runepreview.json.optional
import com.betterrun.runepreview.json.parseJson
import com.betterrun.runepreview.json.string

/** What a runner did in Rune. `rune-app/src/model.rs` writes the same JSON. */
internal sealed interface Action {
    data class OpenTab(val tab: Tab) : Action
    data class CoverMap(val cover: Cover) : Action

    /** The recorder carries these out. The other two only change what the window shows. */
    sealed interface ForRecorder : Action

    /** [run] is the run whose page the button was on. */
    data class Press(val command: Command, val run: String? = null) : ForRecorder
    data class OpenRun(val run: String) : ForRecorder
    data object CloseRun : ForRecorder
    data object RefreshHistory : ForRecorder
    data class SelectBelt(val belt: String) : ForRecorder
}

internal enum class Command(val key: String) {
    START("start"),
    START_WITHOUT_HEART_RATE("startWithoutHeartRate"),
    PAUSE("pause"),
    RESUME("resume"),
    REVIEW("review"),
    SAVE("save"),
    DISCARD("discard"),
    RETRY_SAVE("retrySave"),
    FIND_GPS("findGps"),
    FIND_BELTS("findBelts"),
    FORGET_BELT("forgetBelt"),
    SHOW_DIAGNOSTICS("showDiagnostics"),
    EXPORT("export"),
}

/** How much of the record screen Rune covers. The map fills the rest. */
internal enum class Cover(val key: String) { MAP("map"), DRAWER("drawer"), STATS("stats") }

/** One action that can't be read doesn't stop the others. [problems] says what was wrong, for the log. */
internal data class ReadActions(val actions: List<Action>, val problems: List<String>)

internal fun readActions(text: String): ReadActions {
    val actions = mutableListOf<Action>()
    val problems = mutableListOf<String>()
    val items = try {
        (parseJson(text) as? JsonArray ?: throw JsonError("should be a list")).items
    } catch (error: JsonError) {
        return ReadActions(actions, listOf("actions: ${error.message}"))
    }
    items.forEachIndexed { index, item ->
        try {
            actions.add(action(item))
        } catch (error: JsonError) {
            problems.add("actions[$index]: ${error.message}")
        }
    }
    return ReadActions(actions, problems)
}

private fun action(value: JsonValue): Action {
    val fields = value as? JsonObject ?: throw JsonError("should be an object")
    fun only(vararg names: String) = fields.allowOnly("action", *names)
    return when (fields.string("action")) {
        "press" -> {
            only("command", "run")
            Action.Press(fields.choice("command", Command.entries, Command::key), fields.optional("run", JsonObject::string))
        }
        "openTab" -> {
            only("tab")
            // Rune has no button for Account.
            Action.OpenTab(fields.choice("tab", listOf(Tab.HISTORY, Tab.RECORD), Tab::key))
        }
        "openRun" -> {
            only("run")
            Action.OpenRun(fields.string("run"))
        }
        "closeRun" -> Action.CloseRun.also { only() }
        "refreshHistory" -> Action.RefreshHistory.also { only() }
        "selectBelt" -> {
            only("belt")
            Action.SelectBelt(fields.string("belt"))
        }
        "coverMap" -> {
            only("cover")
            Action.CoverMap(fields.choice("cover", Cover.entries, Cover::key))
        }
        else -> throw JsonError("isn't a known action", "action")
    }
}

private fun <T> JsonObject.choice(name: String, choices: List<T>, key: (T) -> String): T {
    val value = string(name)
    return choices.firstOrNull { key(it) == value } ?: throw JsonError("\"$value\" isn't a known $name", name)
}
