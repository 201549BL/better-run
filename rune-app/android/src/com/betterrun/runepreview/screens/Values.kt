package com.betterrun.runepreview.screens

import java.util.Locale
import kotlin.math.roundToInt

internal fun duration(seconds: Double): String {
    val value = seconds.coerceAtLeast(0.0).toLong()
    return String.format(Locale.ROOT, "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
}

/** Null when it isn't known, which isn't the same as zero. */
internal fun kilometres(metres: Double?): String? = metres?.let { String.format(Locale.ROOT, "%.2f", it / 1000) }

/** Minutes per kilometre. Null when it isn't known, or when the distance is too short to say. */
internal fun pace(metres: Double?, seconds: Double): String? {
    if (metres == null || metres < 100 || seconds <= 0) return null
    val value = (seconds * 1000 / metres).roundToInt()
    return String.format(Locale.ROOT, "%d:%02d", value / 60, value % 60)
}

/** For the pages that have room for a word when a value isn't known. */
internal fun distanceOrUnavailable(metres: Double?) = kilometres(metres)?.let { "$it km" } ?: UNAVAILABLE
internal fun paceOrUnavailable(metres: Double?, seconds: Double) = pace(metres, seconds)?.let { "$it /km" } ?: UNAVAILABLE

private const val UNAVAILABLE = "Unavailable"
