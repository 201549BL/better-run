package com.betterrun.runepreview.recorder

/** Where recordings are kept on this phone. Each function throws a [StorageError] when the storage refuses. */
internal interface RunStore {
    /** Whether a database that SQLite couldn't read was set aside, now or earlier. */
    val hasDamagedRecordings: Boolean

    /** Newest first. A newer run that is finished doesn't hide an older one that isn't. */
    fun unfinished(): ReadRuns<RunRecord>

    /** Newest first. [read] gets one recording at a time, because together they can be too large for memory. */
    fun <T> saved(read: (Recording) -> T): ReadRuns<T>

    /** Null if there is no such run. Throws a `JsonError` if this version can't read it. */
    fun recording(id: String): Recording?

    /** Saves the run, the [readings] and maybe a checkpoint together, or nothing at all. */
    fun commit(run: RunRecord, readings: List<Reading>, checkpoint: Boolean)
}
