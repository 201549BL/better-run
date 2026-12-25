package com.betterrun.runepreview.screens

internal enum class Tab(val key: String, val title: String) {
    HISTORY("history", "History"),
    RECORD("record", "Record"),
    ACCOUNT("account", "Account"),
}

/** Everything there is to show, as it was at one moment. The recorder makes a new one when something changes. */
internal data class Content(
    val recorder: Screen.Recorder,
    val history: Screen.History,
    val openRun: OpenRun?,
    val gps: GpsState,
    val location: Coordinate?,
    /** The newest part of the run's route, for Android's map. */
    val route: List<List<Coordinate>>,
)

/** The run page that covers the tabs. */
internal data class OpenRun(val kind: Kind, val screen: Screen.Run) {
    enum class Kind(val title: String, val backLabel: String, val actions: List<Button>) {
        SAVED("Activity", "Back to History", listOf(Button(Command.EXPORT, "Share recording JSON"))),
        REVIEW("Review run", "Back to run", listOf(
            Button(Command.RESUME, "Resume recording"),
            Button(Command.DISCARD, "Discard run", style = Style.DESTRUCTIVE),
            Button(Command.SAVE, "Save locally", style = Style.PRIMARY),
        )),
        DIAGNOSTICS("Recording diagnostics", "Back to run", emptyList()),
    }
}

/** A press from a run's page counts only while that page is open and has the button. A late one can't change another run. */
internal fun Action.Press.isFor(open: OpenRun?) =
    run == null || (open != null && run == open.screen.id && open.kind.actions.any { it.command == command })

/** Rune draws [screen]. Android draws [frame] around it. */
internal data class Page(val screen: Screen, val frame: Frame)

internal data class Frame(
    val tab: Tab,
    /** Android's map is behind Rune's panels, and the bars are hidden. */
    val showsMap: Boolean,
    val openRun: OpenRun.Kind?,
)

/** Chooses the one screen that is shown. An open run covers every tab. */
internal fun page(tab: Tab, content: Content): Page {
    val screen = content.openRun?.screen ?: when (tab) {
        Tab.HISTORY -> content.history
        Tab.RECORD -> content.recorder
        Tab.ACCOUNT -> ACCOUNT
    }
    return Page(screen, Frame(tab, showsMap = screen is Screen.Record, openRun = content.openRun?.kind))
}

private val ACCOUNT = Screen.Account("Your runs stay on this phone. Better Run can’t back them up to an account on Android yet.")
