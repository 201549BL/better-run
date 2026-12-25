package com.betterrun.runepreview.recorder

import com.betterrun.runepreview.Test
import com.betterrun.runepreview.json.JsonError
import com.betterrun.runepreview.json.JsonNumber
import com.betterrun.runepreview.json.JsonObject
import com.betterrun.runepreview.json.JsonString
import com.betterrun.runepreview.json.JsonValue
import com.betterrun.runepreview.json.objects
import com.betterrun.runepreview.json.parseJson
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

/** Every build so far has stored the same bodies. `stored-bodies.txt` has some that the build in 851776b wrote. */
internal class RecordingCodecTests {
    private val stored = File("android/test/stored-bodies.txt").readLines().map {
        it.substringBefore(' ') to parseJson(it.substringAfter(' ')) as JsonObject
    }

    private fun stored(kind: String) = stored.filter { it.first == kind }.map { it.second }
    private val run get() = stored("run").first()
    private fun JsonObject.with(vararg fields: Pair<String, JsonValue>) = JsonObject(this.fields + fields)

    @Test fun `what earlier builds stored comes back the same`() {
        for ((kind, body) in stored) {
            val again = when (kind) {
                "run" -> RecordingCodec.encode(RecordingCodec.run(body))
                RecordingCodec.LOCATIONS -> RecordingCodec.encode(RecordingCodec.location(body))
                RecordingCodec.HEART_RATES -> RecordingCodec.encode(RecordingCodec.heartRate(body))
                RecordingCodec.EVENTS -> RecordingCodec.encode(RecordingCodec.event(body))
                RecordingCodec.CHECKPOINTS -> RecordingCodec.encode(RecordingCodec.checkpoint(body))
                else -> error(kind)
            }
            assertEquals(body, parseJson(again.encode()), kind)
        }
    }

    @Test fun `the samples have every state, event and choice that a build has stored`() {
        val runs = stored("run").map(RecordingCodec::run)
        assertEquals(RunState.entries.toSet(), runs.map { it.state }.toSet())
        assertEquals(setOf(true, false), runs.map { it.heartRate is HeartRateChoice.Belt }.toSet())
        assertEquals(setOf(true, false), runs.map { it.endedAt == null }.toSet())
        assertEquals(RunState.entries.toSet(), stored(RecordingCodec.CHECKPOINTS).map { RecordingCodec.checkpoint(it).state }.toSet())
        val kinds = with(EventKind) { setOf(RECORDING, PAUSE, RESUME, INTERRUPTED, REVIEWING, SAVED, DISCARDED, CAPTURE_STOPPED) }
        assertEquals(kinds, stored(RecordingCodec.EVENTS).map { RecordingCodec.event(it).kind }.toSet())
    }

    @Test fun `a stored belt keeps its name and the packet's exact bytes`() {
        val belt = stored("run").map(RecordingCodec::run).firstNotNullOf { it.heartRate as? HeartRateChoice.Belt }
        assertEquals("Løpe \"belt\" 7/8", belt.source.name)
        val packets = stored(RecordingCodec.HEART_RATES).map(RecordingCodec::heartRate)
        assertEquals(listOf(143, null, null, 300), packets.map { beatsPerMinute(it.packet) })
        assertEquals(listOf<Byte>(0x10, -113, 0, 4), packets.first().packet)
        assertEquals(belt.source, packets.first().source)
    }

    @Test fun `the iPhone's recordings come back the same`() {
        for (name in listOf("splits", "bluetooth-r10", "bluetooth-r11", "empty", "legacy-gps")) {
            val json = Fixtures.json("$name.json")
            assertEquals(json, parseJson(RecordingCodec.encode(Fixtures.recording(json)).encodeForReading()), name)
        }
    }

    @Test fun `an exported run comes back the same, in the shape the iPhone reads`() {
        val json = parseJson(File("contract/android-export.json").readText()) as JsonObject
        assertEquals(json, parseJson(RecordingCodec.encode(Fixtures.recording(json)).encodeForReading()))
    }

    @Test fun `heart rate from the Health app is unreadable, and not left out`() {
        val json = Fixtures.json("legacy-healthkit.json")
        assertFailsWith<JsonError> { Fixtures.recording(json) }
        val error = assertFailsWith<JsonError> { json.objects(RecordingCodec.HEART_RATES, RecordingCodec::heartRate) }
        assertEquals("heartRates[0].evidence: is missing", error.message)
    }

    @Test fun `what this version does not know is an error and never a default`() {
        fun problem(vararg changes: Pair<String, JsonValue>) = assertFailsWith<JsonError> { RecordingCodec.run(run.with(*changes)) }.message
        assertEquals("state: isn't a known state", problem("state" to JsonString("finishing")))
        assertEquals("formatVersion: isn't a known version", problem("formatVersion" to JsonNumber(3.0)))
        assertEquals("heartRate: isn't a known choice", problem("heartRate" to JsonObject("watch" to JsonObject())))
        assertEquals("startedAt: isn't a date", problem("startedAt" to JsonNumber(1e30)))
        // The run is stored again when it changes, and then this would be gone.
        assertEquals("title: isn't a known field", problem("title" to JsonString("Morning run")))

        val packet = stored(RecordingCodec.HEART_RATES).first()
        fun evidence(kind: String, bytes: String) = assertFailsWith<JsonError> {
            RecordingCodec.heartRate(packet.with("evidence" to JsonObject("kind" to JsonString(kind), "packet" to JsonString(bytes))))
        }.message
        assertEquals("evidence.kind: isn't a known kind", evidence("healthKitInterval", ""))
        assertEquals("evidence.packet: isn't Base64", evidence("bluetoothReceipt", "%"))
    }

    @Test fun `an event of a kind this version does not know is kept`() {
        val event = stored(RecordingCodec.EVENTS).first().with("kind" to JsonString("lateArrival"), "detail" to JsonString("one fix"))
        assertEquals(event, RecordingCodec.encode(RecordingCodec.event(event)))
    }

    @Test fun `a value the phone did not have is left out`() {
        val fix = GpsFix("gps:1", Mark(2.0, 1.0, "a"), 2.0, 59.0, 10.0, 5.0)
        assertEquals(
            setOf("id", "delivered", "observedAt", "latitude", "longitude", "horizontalAccuracy"), RecordingCodec.encode(fix).fields.keys,
        )
        assertNull(RecordingCodec.location(RecordingCodec.encode(fix)).speed)
    }
}
