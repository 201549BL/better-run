package com.betterrun.runepreview.recorder

internal enum class StorageFailure { FULL, UNAVAILABLE }

/** Local storage refused. The cause is for diagnostics. People read [storageNotice]. */
internal class StorageError(val failure: StorageFailure, cause: Throwable) :
    Exception("Better Run couldn’t use this phone’s storage. Try again.", cause)

/** What a failed write means for the run on screen. */
internal enum class Capture {
    /** Readings still arrive, and wait in memory. */
    RUNNING,
    /** The runner paused, so the run isn't being added to. */
    PAUSED,
    /** Too many are waiting, so new ones aren't taken. */
    STOPPED,
    /** The recording was interrupted while readings were waiting. */
    ENDED,
    /** No readings are waiting. */
    IDLE,
}

internal fun storageNotice(failure: StorageFailure, capture: Capture): String {
    val problem = when (failure) {
        StorageFailure.FULL -> "This phone’s storage is full."
        StorageFailure.UNAVAILABLE -> "This phone can’t save right now."
    }
    val meaning = when (capture) {
        Capture.RUNNING -> "Your run is still being recorded."
        Capture.PAUSED -> "Your run is paused."
        Capture.STOPPED -> "New GPS and heart rate aren’t being recorded."
        Capture.ENDED -> "The end of your run isn’t saved yet."
        Capture.IDLE -> null
    }
    val next = when (failure) {
        StorageFailure.FULL -> if (meaning == null) "Free some space, then try again." else "Free some space and keep the app open."
        StorageFailure.UNAVAILABLE -> if (meaning == null) "Try again." else "Keep the app open while it tries again."
    }
    return listOfNotNull(problem, meaning, next).joinToString(" ")
}
