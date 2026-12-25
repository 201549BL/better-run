package com.betterrun.runepreview.screens

import com.betterrun.runepreview.Test
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.parseJson
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Rust reads the same samples in `rune-app/src/tests.rs`. */
internal class ContractTests {
    private val account = page(Tab.ACCOUNT, Content(Samples.ready, Samples.history, null, GpsState.READY, null, emptyList())).screen
    private val screens = mapOf(
        "android-ready" to Samples.ready,
        "android-recording" to Samples.recording,
        "android-recovery" to Samples.recovery,
        "android-history" to Samples.history,
        "android-account" to account,
        "android-review" to Samples.review.screen,
        "android-run" to Samples.saved.screen,
    )

    @Test fun `every screen is encoded the way its sample looks`() {
        for ((name, screen) in screens) assertEquals(parseJson(Samples.text(name)), parseJson(screen.json().encode()), name)
    }

    @Test fun `every Android sample is checked here`() {
        // The export isn't a message to Rune. The codec's tests read it.
        assertEquals(Samples.names - "android-export", screens.keys + "android-actions")
    }

    @Test fun `every action is read`() {
        val expected = listOf(
            Action.Press(Command.START), Action.Press(Command.START_WITHOUT_HEART_RATE), Action.Press(Command.PAUSE),
            Action.Press(Command.RESUME), Action.Press(Command.REVIEW), Action.Press(Command.SAVE, Samples.FIRST),
            Action.Press(Command.DISCARD, Samples.FIRST), Action.Press(Command.RETRY_SAVE), Action.Press(Command.FIND_GPS),
            Action.Press(Command.FIND_BELTS), Action.Press(Command.FORGET_BELT), Action.Press(Command.SHOW_DIAGNOSTICS),
            Action.Press(Command.EXPORT, Samples.THIRD),
            Action.OpenTab(Tab.HISTORY), Action.OpenTab(Tab.RECORD), Action.OpenRun(Samples.THIRD), Action.CloseRun,
            Action.RefreshHistory, Action.SelectBelt("C8:9A:01:23:45:67"),
            Action.CoverMap(Cover.MAP), Action.CoverMap(Cover.DRAWER), Action.CoverMap(Cover.STATS),
        )
        assertEquals(ReadActions(expected, emptyList()), readActions(Samples.text("android-actions")))
        // The samples have every command, so a new one can't be left out of them.
        assertEquals(Command.entries, expected.filterIsInstance<Action.Press>().map { it.command })
    }

    @Test fun `an action that is not known is reported and the others still count`() {
        val sent = readActions(
            """[{"action":"closeRun"},{"action":"centerMap"},{"action":"press","command":"finish","run":null},{"action":"press","run":null},
            {"action":"openTab","tab":"account"},{"action":"closeRun","run":"r"},{"action":"openRun","run":null},7,{"action":"refreshHistory"}]""",
        )
        assertEquals(listOf(Action.CloseRun, Action.RefreshHistory), sent.actions)
        assertEquals(
            listOf(
                "actions[1]: action: isn't a known action", "actions[2]: command: \"finish\" isn't a known command",
                "actions[3]: command: is missing", "actions[4]: tab: \"account\" isn't a known tab",
                "actions[5]: run: isn't a known field", "actions[6]: run: should be a text", "actions[7]: should be an object",
            ),
            sent.problems,
        )
        for (text in listOf("", "{}", "[{]")) {
            val unreadable = readActions(text)
            assertTrue(unreadable.actions.isEmpty())
            assertEquals(1, unreadable.problems.size)
        }
        assertEquals(ReadActions(emptyList(), emptyList()), readActions("[]"))
    }

    @Test fun `a value that is not known is left out`() {
        val unknown = Samples.recording.copy(distance = null, pace = null, splitPace = null, alert = null)
        val left = (parseJson(unknown.json().encode()) as JsonObject).fields.keys
        val all = (parseJson(Samples.recording.json().encode()) as JsonObject).fields.keys
        assertEquals(setOf("distance", "pace", "splitPace", "alert"), all - left)
    }
}
