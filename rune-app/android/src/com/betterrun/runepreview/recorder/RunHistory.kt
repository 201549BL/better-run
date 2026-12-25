package com.betterrun.runepreview.recorder

/** Runs that were each read on their own, so one that can't be read doesn't hide the others. */
internal data class ReadRuns<T>(val runs: List<T>, val unreadable: Int)

/** What the app knows about the saved runs. After a failed read, that is still what the last good one found. */
internal data class RunHistory<T>(val runs: List<T> = emptyList(), val unreadable: Int = 0, val failed: Boolean = false) {
    fun readFailed() = copy(failed = true)

    /** Null means that these are all the runs there are, so an empty list can be shown as "none yet". */
    val issue: String? get() = when {
        failed -> "Better Run couldn’t read the runs on this phone. Try again."
        unreadable == 1 -> "One run on this phone couldn’t be read. It hasn’t been deleted."
        unreadable > 1 -> "$unreadable runs on this phone couldn’t be read. They haven’t been deleted."
        else -> null
    }
}
