package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.time.Instant
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class DamagedRecordingsTests {
    private val folder: File = Files.createTempDirectory("damaged-recordings").toFile().also { it.deleteOnExit() }
    private val database = File(folder, "recordings.sqlite")
    private val damaged = DamagedRecordings(database, now = { Instant.parse("2026-12-25T10:11:12Z") })

    private fun write(text: String) {
        for (suffix in listOf("", "-wal", "-shm")) File(folder, database.name + suffix).writeText(text + suffix)
    }

    private fun contents(kept: File) = kept.listFiles().orEmpty().associate { it.name to it.readText() }

    private fun expected(text: String) =
        listOf("", "-wal", "-shm").associate { database.name + it to text + it }

    @Test fun `the database and its companions move together and a new one can start`() {
        write("first")
        assertFalse(damaged.exist())
        val kept = assertNotNull(damaged.setAside())
        assertEquals("recordings-damaged-20261225-101112", kept.name)
        assertEquals(expected("first"), contents(kept))
        assertEquals(listOf(kept.name), folder.list().orEmpty().toList())
        assertTrue(damaged.exist())
        folder.deleteRecursively()
    }

    @Test fun `a second damaged database in the same second does not replace the first`() {
        write("first")
        val first = assertNotNull(damaged.setAside())
        write("second")
        val second = assertNotNull(damaged.setAside())
        assertNotEquals(first, second)
        assertEquals(expected("first"), contents(first))
        assertEquals(expected("second"), contents(second))
        folder.deleteRecursively()
    }

    @Test fun `files that cannot be moved stay where they were`() {
        write("first")
        folder.setWritable(false)
        assertNull(damaged.setAside())
        folder.setWritable(true)
        assertEquals(expected("first"), contents(folder))
        assertFalse(damaged.exist())
        folder.deleteRecursively()
    }

    @Test fun `a move that fails halfway is undone`() {
        write("first")
        val stuck = DamagedRecordings(database, move = { from, to ->
            if (from == database) throw IOException("stuck")
            Files.move(from.toPath(), to.toPath())
        })
        assertNull(stuck.setAside())
        assertEquals(expected("first"), contents(folder))
        folder.deleteRecursively()
    }

    @Test fun `there is nothing to keep without a database`() {
        assertNull(damaged.setAside())
        assertFalse(damaged.exist())
        folder.deleteRecursively()
    }
}
