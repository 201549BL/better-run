package com.betterrun.runepreview.recorder

/**
 * Readings that local storage hasn't confirmed yet, oldest first.
 *
 * They exist only in memory, so there is a limit, the same as on the iPhone. The reading that reaches it is
 * kept, and the recorder stops listening until a write works.
 */
internal class HeldReadings(private val maxCount: Int = 1_000, private val maxPacketBytes: Int = 1_048_576) {
    private val waiting = ArrayDeque<Reading>()

    val isEmpty get() = waiting.isEmpty()
    val isFull get() = waiting.size >= maxCount || waiting.sumOf { (it as? HeartRatePacket)?.packet?.size ?: 0 } >= maxPacketBytes

    /** Whether a GPS fix or heart rate is waiting, and not only a note of what happened. */
    val hasObservations get() = waiting.any { it !is RecordingEvent }
    val lastDelivered get() = waiting.lastOrNull()?.delivered

    fun hold(reading: Reading) {
        waiting.addLast(reading)
    }

    /** Lets go of the readings only when [write] returns. If it throws, all of them stay for the next try. */
    fun save(write: (List<Reading>) -> Unit) {
        write(waiting.toList())
        waiting.clear()
    }
}
