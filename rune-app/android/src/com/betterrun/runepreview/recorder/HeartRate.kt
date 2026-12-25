package com.betterrun.runepreview.recorder

/**
 * Reads the standard Bluetooth heart-rate packet. Null when it holds no reading: the belt has no skin contact, it
 * says zero, or the packet is cut short or has bytes that shouldn't be there.
 */
internal fun beatsPerMinute(packet: List<Byte>): Int? {
    val bytes = packet.map { it.toInt() and 0xff }
    val flags = bytes.firstOrNull() ?: return null
    val isWide = flags and 0x01 != 0
    var end = if (isWide) 3 else 2
    if (bytes.size < end) return null
    val bpm = bytes[1] + if (isWide) bytes[2] * 256 else 0
    val hasEnergy = flags and 0x08 != 0
    if (hasEnergy) end += 2
    val hasIntervals = flags and 0x10 != 0
    val left = bytes.size - end
    if (if (hasIntervals) left <= 0 || left % 2 != 0 else left != 0) return null
    val isOffSkin = flags and 0x06 == 0x04
    return bpm.takeIf { it > 0 && !isOffSkin }
}

/** [average] counts each reading for as long as it lasted. [coveredSeconds] is how much active time had one. */
internal data class HeartRateSummary(val average: Double, val maximum: Int, val coveredSeconds: Double)

/** Null when no active time had a reading. A reading lasts until the next packet, and at most five seconds. */
internal fun heartRateSummary(recording: Recording, timeline: ActiveTimeline, clocks: ClockTimeline): HeartRateSummary? {
    val belt = recording.run.heartRate as? HeartRateChoice.Belt ?: return null
    val duration = timeline.activeSeconds?.takeIf { timeline.isConsistent } ?: return null
    val packets = recording.heartRates.filter { it.source.id == belt.source.id }
    val arrivals = packets.filter { it.delivered.uptime >= 0 }.groupBy { it.delivered.epoch }.mapValues { Arrivals(it.value) }
    val moments = packets.groupBy { it.delivered.utc }.toSortedMap().toList()
    var covered = 0.0
    var beats = 0.0
    var maximum = 0
    moments.forEachIndexed { index, (utc, together) ->
        val first = together.first()
        val bpm = together.map { beatsPerMinute(it.packet) }.distinct().singleOrNull() ?: return@forEachIndexed
        if (together.any { it.delivered.epoch != first.delivered.epoch || clocks.validUntil(it.delivered) == null }) return@forEachIndexed
        val clockEnd = clocks.validUntil(first.delivered) ?: return@forEachIndexed
        val piece = timeline.piece(utc) ?: return@forEachIndexed
        val longest = arrivals[first.delivered.epoch]?.secondsFrom(utc, together.maxOf { it.delivered.uptime }) ?: return@forEachIndexed
        val next = moments.getOrNull(index + 1)?.first ?: Double.POSITIVE_INFINITY
        val end = minOf(utc + MAX_READING_SECONDS, clockEnd, minOf(piece.end, next))
        if (end <= utc) return@forEachIndexed
        val from = piece.window.activeTime(utc).coerceAtMost(duration)
        val to = minOf(piece.window.activeTime(end), duration, from + longest)
        if (to <= from) return@forEachIndexed
        covered += to - from
        beats += (to - from) * bpm
        maximum = maxOf(maximum, bpm)
    }
    return if (covered > 0) HeartRateSummary(beats / covered, maximum, covered.coerceAtMost(duration)) else null
}

/** The packets from one run of the app, in the order they arrived. */
private class Arrivals(packets: List<HeartRatePacket>) {
    private val marks = packets.map { it.delivered }.sortedWith(compareBy({ it.uptime }, { it.utc }))
    private val latest = marks.runningFold(Double.NEGATIVE_INFINITY) { latest, mark -> maxOf(latest, mark.utc) }.drop(1)

    /** How long the reading at this moment can last, or null if the wall clock went backwards around it. */
    fun secondsFrom(utc: Double, uptime: Double): Double? {
        val count = countUntil(marks) { it.uptime < uptime || (it.uptime == uptime && it.utc <= utc) }
        if (count == 0 || latest[count - 1] > utc) return null
        val next = marks.getOrNull(count) ?: return MAX_READING_SECONDS
        return if (next.utc < utc) null else minOf(MAX_READING_SECONDS, next.uptime - uptime)
    }
}

private const val MAX_READING_SECONDS = 5.0
