package com.betterrun.runepreview.recorder

/** Something recorded during a run. Once it's stored, it never changes. */
internal sealed interface Reading {
    val id: String

    /** When this phone got it. */
    val delivered: Mark
}

/** [observedAt] is when the position was measured, in UTC seconds. */
internal data class GpsFix(
    override val id: String,
    override val delivered: Mark,
    val observedAt: Double,
    val latitude: Double,
    val longitude: Double,
    val horizontalAccuracy: Double,
    val altitude: Double? = null,
    val verticalAccuracy: Double? = null,
    val speed: Double? = null,
    val course: Double? = null,
    val source: String? = null,
) : Reading

/** Exactly what the belt sent. A belt doesn't say when it measured, so the only time is when the packet arrived. */
internal data class HeartRatePacket(
    override val id: String,
    override val delivered: Mark,
    val source: CaptureSource,
    val packet: List<Byte>,
) : Reading

/** Something worth knowing that isn't a measurement. */
internal data class RecordingEvent(
    override val id: String,
    override val delivered: Mark,
    val kind: EventKind,
    val detail: String = "",
) : Reading

/** Each [tag] is saved, so it never changes. Recordings can hold kinds that this version doesn't know. */
internal data class EventKind(val tag: String) {
    companion object {
        val RECORDING = EventKind("recording")
        val PAUSE = EventKind("pause")
        val RESUME = EventKind("resume")
        val INTERRUPTED = EventKind("interrupted")
        val REVIEWING = EventKind("reviewing")
        val SAVED = EventKind("saved")
        val DISCARDED = EventKind("discarded")
        val CAPTURE_STOPPED = EventKind("captureStopped")
    }
}

/** How far a run had come at one moment. */
internal data class Checkpoint(val at: Mark, val state: RunState, val activeSeconds: Double)

/** A run and everything recorded during it, in the order it was saved. */
internal data class Recording(
    val run: RunRecord,
    val locations: List<GpsFix>,
    val heartRates: List<HeartRatePacket>,
    val events: List<RecordingEvent>,
    val checkpoints: List<Checkpoint>,
)
