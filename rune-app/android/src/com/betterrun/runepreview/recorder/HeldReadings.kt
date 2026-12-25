package com.betterrun.runepreview.recorder

/** One piece of evidence for a run, already encoded the way it will be stored. */
internal data class Reading(val kind: String, val id: String, val body: String, val received: Mark)

/**
 * Readings that local storage hasn't confirmed yet, oldest first.
 *
 * They exist only in memory, so there is a limit, the same as on the iPhone. The reading that reaches it is
 * kept, and the recorder stops listening until a write works.
 */
internal class HeldReadings(private val maxCount: Int = 1_000, private val maxBytes: Int = 1_048_576) {
    private val waiting = ArrayDeque<Reading>()
    private var bytes = 0

    val isEmpty get() = waiting.isEmpty()
    val isFull get() = waiting.size >= maxCount || bytes >= maxBytes
    /** Whether a GPS fix or heart rate is waiting, and not only a note of what happened. */
    val hasObservations get() = waiting.any { it.kind != "events" }
    val lastReceived get() = waiting.lastOrNull()?.received

    fun hold(reading: Reading) {
        waiting.addLast(reading)
        bytes += reading.body.encodeToByteArray().size
    }

    /** Lets go of the readings only when [write] returns. If it throws, all of them stay for the next try. */
    fun save(write: (List<Reading>) -> Unit) {
        write(waiting.toList())
        waiting.clear()
        bytes = 0
    }
}
