package com.betterrun.runepreview.screens

import com.betterrun.runepreview.recorder.StorageFailure

/** What the runner asked for, and how they read that it didn't happen. */
internal enum class Attempt(val problem: String) {
    START("The run didn’t start."),
    PAUSE("The run isn’t paused."),
    RESUME("The run didn’t continue."),
    FINISH("The run isn’t finished yet."),
    SAVE("The run isn’t saved yet."),
    DISCARD("The run isn’t discarded."),
    OPEN("Better Run couldn’t load this run’s details."),
    EXPORT("The recording isn’t shared."),
    FIND_BELTS("Better Run can’t look for belts."),
    SELECT_BELT("Your heart-rate belt didn’t change."),
}

/** Why, and what to do about it. */
internal enum class Reason(val explanation: String) {
    STORAGE_FULL("This phone’s storage is full. Free some space, then try again."),
    STORAGE_UNAVAILABLE("This phone couldn’t read or write Better Run’s recordings. Try again."),
    UNREADABLE("This version of Better Run can’t read it. It hasn’t been deleted."),
    MISSING("This recording is no longer on this phone."),
    NO_LOCATION_PERMISSION("Better Run can’t use your precise location. Allow it in Settings, then try again."),
    NO_POSITION("Better Run needs your precise location. Go outside, wait for GPS, then try again."),
    BELT_NOT_READY("Your heart-rate belt isn’t sending readings yet. Wear it, wait for a reading, then try again."),
    BELT_NOT_FOUND("It wasn’t found in the last search. Search again."),
    NO_BLUETOOTH_PERMISSION("Allow Nearby devices for Better Run in Settings, then try again."),
    BACKGROUND_REFUSED("Android didn’t let Better Run record in the background. Try again.");

    val isAboutStorage get() = this == STORAGE_FULL || this == STORAGE_UNAVAILABLE
}

/** Something the runner asked for that didn't happen. */
internal data class Failure(val attempt: Attempt, val reason: Reason) {
    val message get() = "${attempt.problem} ${reason.explanation}"
}

internal val StorageFailure.reason get() = when (this) {
    StorageFailure.FULL -> Reason.STORAGE_FULL
    StorageFailure.UNAVAILABLE -> Reason.STORAGE_UNAVAILABLE
}
