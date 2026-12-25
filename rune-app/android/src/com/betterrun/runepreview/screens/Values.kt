package com.betterrun.runepreview.screens

import com.betterrun.runepreview.recorder.secondsPerKilometre
import java.math.BigDecimal
import java.math.RoundingMode
import java.util.Locale
import kotlin.math.roundToLong

// The iPhone rounds each of these the same way, so both show the same text for the same run.

internal fun duration(seconds: Double): String {
    val value = seconds.coerceAtLeast(0.0).roundToLong()
    return String.format(Locale.ROOT, "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
}

/** Null when it isn't known, which isn't the same as zero. */
internal fun kilometres(metres: Double?): String? =
    metres?.let { BigDecimal.valueOf(it / 1000).setScale(2, RoundingMode.HALF_EVEN).toPlainString() }

/** Minutes per kilometre. Null when it isn't known, or when the distance is too short to say. */
internal fun pace(metres: Double?, seconds: Double?): String? {
    val value = secondsPerKilometre(metres, seconds)?.roundToLong() ?: return null
    return String.format(Locale.ROOT, "%d:%02d", value / 60, value % 60)
}

/** For the pages that have room for a word when a value isn't known. */
internal fun distanceOrUnavailable(metres: Double?) = kilometres(metres)?.let { "$it km" } ?: UNAVAILABLE
internal fun paceOrUnavailable(metres: Double?, seconds: Double?) = pace(metres, seconds)?.let { "$it /km" } ?: UNAVAILABLE

private const val UNAVAILABLE = "Unavailable"
