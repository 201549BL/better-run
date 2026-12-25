package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.json.JsonArray
import com.betterrun.runepreview.json.JsonBoolean
import com.betterrun.runepreview.json.JsonError
import com.betterrun.runepreview.json.JsonNumber
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.JsonString
import com.betterrun.runepreview.json.allowOnly
import com.betterrun.runepreview.json.boolean
import com.betterrun.runepreview.json.integer
import com.betterrun.runepreview.json.nested
import com.betterrun.runepreview.json.number
import com.betterrun.runepreview.json.objects
import com.betterrun.runepreview.json.optional
import com.betterrun.runepreview.json.string
import java.util.Base64

/**
 * How a recording is stored on this phone and shared from it. The iPhone imports the same JSON.
 *
 * Reading throws a [JsonError] for anything this version doesn't know, also a new field. A run is written again
 * each time it changes, so a field that was skipped here would be lost.
 */
internal object RecordingCodec {
    // ── Writing ──

    fun encode(run: RunRecord) = JsonObject(
        "id" to JsonObject("value" to JsonString(run.id)),
        "generation" to JsonString(run.generation),
        "state" to JsonString(run.state.tag),
        "startedAt" to JsonNumber(run.startedAt),
        "endedAt" to number(run.endedAt),
        "localOffsetSeconds" to JsonNumber(run.localOffsetSeconds.toDouble()),
        "appVersion" to JsonString(run.appVersion),
        "formatVersion" to JsonNumber(run.formatVersion.toDouble()),
        "heartRate" to when (val choice = run.heartRate) {
            HeartRateChoice.GpsOnly -> JsonObject("gpsOnly" to JsonObject())
            is HeartRateChoice.Belt -> JsonObject("source" to JsonObject("_0" to encode(choice.source)))
        },
        "activeSeconds" to JsonNumber(run.activeSeconds),
        "intervals" to JsonArray(run.intervals.map {
            JsonObject(
                "start" to JsonNumber(it.start), "end" to number(it.end), "seconds" to JsonNumber(it.seconds),
                "clockAmbiguous" to JsonBoolean(it.clockAmbiguous),
            )
        }),
        "checkpoint" to encode(run.checkpoint),
        "revision" to JsonNumber(run.revision.toDouble()),
    )

    fun encode(reading: Reading): JsonObject = when (reading) {
        is GpsFix -> JsonObject(
            "id" to JsonString(reading.id), "delivered" to encode(reading.delivered), "observedAt" to JsonNumber(reading.observedAt),
            "latitude" to JsonNumber(reading.latitude), "longitude" to JsonNumber(reading.longitude),
            "horizontalAccuracy" to JsonNumber(reading.horizontalAccuracy), "altitude" to number(reading.altitude),
            "verticalAccuracy" to number(reading.verticalAccuracy), "speed" to number(reading.speed),
            "course" to number(reading.course), "source" to reading.source?.let(::JsonString),
        )
        is HeartRatePacket -> JsonObject(
            "id" to JsonString(reading.id), "delivered" to encode(reading.delivered), "source" to encode(reading.source),
            "evidence" to JsonObject(
                "kind" to JsonString(BLUETOOTH),
                "packet" to JsonString(Base64.getEncoder().encodeToString(reading.packet.toByteArray())),
            ),
        )
        is RecordingEvent -> JsonObject(
            "id" to JsonString(reading.id), "at" to encode(reading.delivered), "kind" to JsonString(reading.kind.tag),
            "detail" to JsonString(reading.detail),
        )
    }

    fun encode(checkpoint: Checkpoint) = JsonObject(
        "at" to encode(checkpoint.at), "state" to JsonString(checkpoint.state.tag), "activeSeconds" to JsonNumber(checkpoint.activeSeconds),
    )

    fun encode(recording: Recording) = JsonObject(
        "run" to encode(recording.run),
        LOCATIONS to JsonArray(recording.locations.map(::encode)),
        HEART_RATES to JsonArray(recording.heartRates.map(::encode)),
        EVENTS to JsonArray(recording.events.map(::encode)),
        CHECKPOINTS to JsonArray(recording.checkpoints.map(::encode)),
    )

    private fun encode(mark: Mark) = JsonObject(
        "utc" to JsonNumber(mark.utc), "uptime" to JsonNumber(mark.uptime), "epoch" to JsonString(mark.epoch),
    )

    private fun encode(source: CaptureSource) = JsonObject(
        "id" to JsonString(source.id), "name" to JsonString(source.name), "device" to source.device?.let(::JsonString),
    )

    private fun number(value: Double?) = value?.let(::JsonNumber)

    // ── Reading ──

    fun run(body: JsonObject): RunRecord {
        body.allowOnly(
            "id", "generation", "state", "startedAt", "endedAt", "localOffsetSeconds", "appVersion", "formatVersion", "heartRate",
            "activeSeconds", "intervals", "checkpoint", "revision",
        )
        return RunRecord(
            id = body.nested("id") { it.allowOnly("value"); it.string("value") },
            generation = body.string("generation"),
            state = body.state(),
            startedAt = body.number("startedAt").also { if (it !in DATES) throw JsonError("isn't a date", "startedAt") },
            endedAt = body.optional("endedAt", JsonObject::number),
            localOffsetSeconds = body.integer("localOffsetSeconds"),
            appVersion = body.string("appVersion"),
            formatVersion = body.integer("formatVersion").also {
                if (it !in 1..2) throw JsonError("isn't a known version", "formatVersion")
            },
            heartRate = body.nested("heartRate", ::heartRateChoice),
            activeSeconds = body.number("activeSeconds"),
            intervals = body.objects("intervals") {
                it.allowOnly("start", "end", "seconds", "clockAmbiguous")
                ActiveInterval(
                    it.number("start"), it.optional("end", JsonObject::number), it.number("seconds"), it.boolean("clockAmbiguous"),
                )
            },
            checkpoint = body.nested("checkpoint", ::mark),
            revision = body.integer("revision"),
        )
    }

    fun location(body: JsonObject): GpsFix {
        body.allowOnly(
            "id", "delivered", "observedAt", "latitude", "longitude", "horizontalAccuracy", "altitude", "verticalAccuracy", "speed",
            "course", "source",
        )
        return GpsFix(
            body.string("id"), body.nested("delivered", ::mark), body.number("observedAt"), body.number("latitude"),
            body.number("longitude"), body.number("horizontalAccuracy"), body.optional("altitude", JsonObject::number),
            body.optional("verticalAccuracy", JsonObject::number), body.optional("speed", JsonObject::number),
            body.optional("course", JsonObject::number), body.optional("source", JsonObject::string),
        )
    }

    /** Only packets straight from a belt. The iPhone's first builds stored readings from the Health app instead. */
    fun heartRate(body: JsonObject): HeartRatePacket {
        val packet = body.nested("evidence") {
            it.allowOnly("kind", "packet")
            if (it.string("kind") != BLUETOOTH) throw JsonError("isn't a known kind", "kind")
            try {
                Base64.getDecoder().decode(it.string("packet")).toList()
            } catch (_: IllegalArgumentException) {
                throw JsonError("isn't Base64", "packet")
            }
        }
        body.allowOnly("id", "delivered", "source", "evidence")
        return HeartRatePacket(body.string("id"), body.nested("delivered", ::mark), body.nested("source", ::source), packet)
    }

    fun event(body: JsonObject): RecordingEvent {
        body.allowOnly("id", "at", "kind", "detail")
        return RecordingEvent(body.string("id"), body.nested("at", ::mark), EventKind(body.string("kind")), body.string("detail"))
    }

    fun checkpoint(body: JsonObject): Checkpoint {
        body.allowOnly("at", "state", "activeSeconds")
        return Checkpoint(body.nested("at", ::mark), body.state(), body.number("activeSeconds"))
    }

    private fun JsonObject.state(): RunState {
        val tag = string("state")
        return RunState.entries.firstOrNull { it.tag == tag } ?: throw JsonError("isn't a known state", "state")
    }

    private fun heartRateChoice(body: JsonObject): HeartRateChoice = when (body.fields.keys) {
        setOf("gpsOnly") -> HeartRateChoice.GpsOnly
        setOf("source") -> HeartRateChoice.Belt(body.nested("source") { it.allowOnly("_0"); it.nested("_0", ::source) })
        else -> throw JsonError("isn't a known choice")
    }

    private fun source(body: JsonObject): CaptureSource {
        body.allowOnly("id", "name", "device")
        return CaptureSource(body.string("id"), body.string("name"), body.optional("device", JsonObject::string))
    }

    private fun mark(body: JsonObject): Mark {
        body.allowOnly("utc", "uptime", "epoch")
        return Mark(body.number("utc"), body.number("uptime"), body.string("epoch"))
    }

    // The names of the lists in a shared recording. A stored reading carries the same one.
    const val LOCATIONS = "locations"
    const val HEART_RATES = "heartRates"
    const val EVENTS = "events"
    const val CHECKPOINTS = "checkpoints"

    private const val BLUETOOTH = "bluetoothReceipt"

    /** From 1970 to the end of 9999. History has to be able to write when a run started. */
    private val DATES = 0.0..253_402_300_799.0
}
