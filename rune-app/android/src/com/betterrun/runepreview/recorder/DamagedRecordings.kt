package com.betterrun.runepreview.recorder

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/**
 * Keeps a database that SQLite can't read, so that a new one can take its place.
 *
 * Each one gets a folder of its own beside [database]. Creating a folder fails if the name is taken, so an
 * earlier one is never overwritten. The files keep their names, so SQLite tools can still open them together.
 */
internal class DamagedRecordings(
    private val database: File,
    private val now: () -> Instant = Instant::now,
    private val move: (File, File) -> Unit = { from, to -> Files.move(from.toPath(), to.toPath()) },
) {
    private val parent: File get() = database.absoluteFile.parentFile

    fun exist(): Boolean = parent.listFiles().orEmpty().any {
        it.name.startsWith(PREFIX) && File(it, database.name).exists()
    }

    /** Returns the folder, or null if the files couldn't be moved. Then they are where they were. */
    fun setAside(): File? {
        // The database goes last. If the app stops halfway, the next launch still finds it and tries again.
        val files = listOf("-wal", "-shm", "-journal", "").map { File(parent, database.name + it) }.filter(File::exists)
        if (files.isEmpty()) return null
        val folder = newFolder() ?: return null
        val moved = mutableListOf<File>()
        try {
            for (file in files) {
                move(file, File(folder, file.name))
                moved.add(file)
            }
        } catch (_: IOException) {
            // Without its -wal, a database can lose its latest writes. Put back what was moved.
            for (file in moved) File(folder, file.name).renameTo(file)
            folder.delete()
            return null
        }
        return folder
    }

    private fun newFolder(): File? {
        val stamp = STAMP.format(now())
        for (attempt in 1..MAX_ATTEMPTS) {
            val folder = File(parent, if (attempt == 1) "$PREFIX$stamp" else "$PREFIX$stamp-$attempt")
            if (folder.mkdir()) return folder
            if (!folder.exists()) return null
        }
        return null
    }

    companion object {
        const val HISTORY_NOTE = "Some older recordings are in a damaged file that Better Run can’t open. " +
            "The file is still on this phone."

        const val NOTICE = "The recordings file was damaged and couldn’t be opened. " +
            "Better Run kept it on this phone and started a new one. " +
            "Everything recorded before that is in the old file."

        private const val PREFIX = "recordings-damaged-"
        private const val MAX_ATTEMPTS = 100
        private val STAMP = DateTimeFormatter.ofPattern("yyyyMMdd-HHmmss").withZone(ZoneOffset.UTC)
    }
}
