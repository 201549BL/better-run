package com.betterrun.runepreview.recorder

/** A moment on both clocks. [uptime] only compares within one [epoch], which is one run of the app. */
internal data class Mark(val utc: Double, val uptime: Double, val epoch: String) {
    companion object
}
