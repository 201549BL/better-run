package com.betterrun.runepreview.screens

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class PageTests {
    private val content = Content(Samples.recording, Samples.history, openRun = null, GpsState.READY, location = null, route = emptyList())

    @Test fun `each tab shows its own screen`() {
        assertEquals(Page(Samples.history, Frame(Tab.HISTORY, showsMap = false, openRun = null)), page(Tab.HISTORY, content))
        assertEquals(Page(Samples.recording, Frame(Tab.RECORD, showsMap = true, openRun = null)), page(Tab.RECORD, content))
        val account = page(Tab.ACCOUNT, content)
        assertTrue(account.screen is Screen.Account)
        assertEquals(Frame(Tab.ACCOUNT, showsMap = false, openRun = null), account.frame)
    }

    @Test fun `the map shows for a record screen and never for recovery`() {
        for (screen in listOf(Samples.ready, Samples.recording)) assertTrue(page(Tab.RECORD, content.copy(recorder = screen)).frame.showsMap)
        for (stopped in Stopped.entries) {
            val recovery = recoveryScreen(stopped, activeSeconds = 20.0, metres = null, canRetrySave = false, notices = emptyList())
            assertEquals(Page(recovery, Frame(Tab.RECORD, showsMap = false, openRun = null)), page(Tab.RECORD, content.copy(recorder = recovery)))
        }
    }

    @Test fun `an open run covers every tab and hides the map`() {
        for (open in listOf(Samples.saved, Samples.review, Samples.diagnostics)) for (tab in Tab.entries) {
            assertEquals(Page(open.screen, Frame(tab, showsMap = false, openRun = open.kind)), page(tab, content.copy(openRun = open)))
        }
    }

    @Test fun `a press counts only on the page it came from`() {
        val save = Action.Press(Command.SAVE, Samples.FIRST)
        assertTrue(save.isFor(Samples.review))
        assertFalse(save.isFor(null))
        assertFalse(save.isFor(Samples.saved))
        assertFalse(save.isFor(Samples.diagnostics))
        // A saved run's page has no Discard, so this would be about another run.
        assertFalse(Action.Press(Command.DISCARD, Samples.THIRD).isFor(Samples.saved))
        assertTrue(Action.Press(Command.EXPORT, Samples.THIRD).isFor(Samples.saved))
        assertTrue(Action.Press(Command.PAUSE).isFor(null))
    }
}
