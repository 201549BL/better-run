package com.betterrun.runepreview.json

import com.betterrun.runepreview.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertNull

internal class JsonTests {
    @Test fun `reads every kind of value`() {
        val text = """ { "text" : "a\"\\\/\b\f\n\r\t\u00e6🏃", "yes":true, "no":false, "none":null,
            "numbers":[0,-0.5,12,1.5e3,2E-2], "empty":[{},[]] }"""
        val expected = JsonObject(
            "text" to JsonString("a\"\\/\b\u000c\n\r\tæ🏃"), "yes" to JsonBoolean(true), "no" to JsonBoolean(false), "none" to JsonNull,
            "numbers" to JsonArray(listOf(0.0, -0.5, 12.0, 1500.0, 0.02).map(::JsonNumber)),
            "empty" to JsonArray(listOf(JsonObject(), JsonArray(emptyList()))),
        )
        assertEquals(expected, parseJson(text))
        assertEquals(expected, parseJson(expected.encode()))
    }

    @Test fun `refuses what JSON does not allow`() {
        val refused = listOf(
            "", " ", "{", "[1", "[1,]", "[,1]", "[1 2]", "{\"a\":1,}", "{\"a\"}", "{\"a\" 1}", "{a:1}", "{'a':1}", "{1:1}",
            "[1]]", "1 2", "nul", "nulls", "True", "NaN", "Infinity", "-Infinity", "undefined",
            "01", "-", "+1", ".5", "1.", "1e", "1e+", "0x10", "1f", "1_000", "1e999", "-1e999",
            "\"", "\"a", "\"\\\"", "\"\\x\"", "\"\\u12\"", "\"\\u12g4\"", "\"\\u+123\"", "\"a\nb\"", "\"a\u0000\"",
            "// note\n1", "[1] // note", "\uFEFF1", "\u00a01", "{\"a\":1,\"a\":2}", "[".repeat(100_000),
        )
        for (text in refused) assertFailsWith<JsonError>("accepted: ${text.take(20)}") { parseJson(text) }
    }

    @Test fun `an unreadable text is not repeated in the error`() {
        val error = assertFailsWith<JsonError> { parseJson("{\"latitude\": 59.9139x}") }
        assertEquals("',' was expected, at character 21", error.message)
    }

    @Test fun `a number that is not finite is refused`() {
        for (value in listOf(Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY)) {
            assertFailsWith<JsonError> { JsonNumber(value) }
        }
    }

    @Test fun `numbers come back exactly as they were`() {
        val values = listOf(0.1, 59.913900000000005, 1798189947.123456, 1e300, 5e-324, -122.0, 9_007_199_254_740_991.0, 1.0E10)
        for (value in values) assertEquals(JsonNumber(value), parseJson(JsonNumber(value).encode()))
        assertEquals("1798189947", JsonNumber(1_798_189_947.0).encode())
    }

    @Test fun `objects are equal in any order, and lists are not`() {
        assertEquals(parseJson("""{"a":1,"b":2}"""), parseJson("""{"b":2.0,"a":1e0}"""))
        assertNotEquals(parseJson("[1,2]"), parseJson("[2,1]"))
    }

    @Test fun `the reader returns typed values`() {
        val run = parseJson("""{"id":"r","seconds":1.5,"revision":3,"ambiguous":false,"mark":{"utc":7},"intervals":[{"start":1},{"start":2}],"end":null}""") as JsonObject
        assertEquals("r", run.string("id"))
        assertEquals(1.5, run.number("seconds"))
        assertEquals(3, run.integer("revision"))
        assertEquals(false, run.boolean("ambiguous"))
        assertEquals(7.0, run.nested("mark") { it.number("utc") })
        assertEquals(listOf(1.0, 2.0), run.objects("intervals") { it.number("start") })
        assertNull(run.optional("end", JsonObject::number))
        assertNull(run.optional("missing", JsonObject::number))
        assertEquals("r", run.optional("id", JsonObject::string))
    }

    @Test fun `an error names the field and where it is`() {
        val run = parseJson("""{"id":4,"revision":1.5,"count":3e9,"mark":{},"intervals":[{"start":1},{"start":"x"},7]}""") as JsonObject
        fun problem(read: () -> Unit) = assertFailsWith<JsonError> { read() }.message
        assertEquals("id: should be a text", problem { run.string("id") })
        assertEquals("id: should be a text", problem { run.optional("id", JsonObject::string) })
        assertEquals("name: is missing", problem { run.string("name") })
        assertEquals("revision: should be a whole number", problem { run.integer("revision") })
        assertEquals("count: should be a whole number", problem { run.integer("count") })
        assertEquals("mark.utc: is missing", problem { run.nested("mark") { it.number("utc") } })
        assertEquals("intervals[1].start: should be a number", problem { run.objects("intervals") { it.number("start") } })
        assertEquals("intervals[2]: should be an object", problem { run.objects("intervals") { } })
        assertEquals("count: isn't a known field", problem { run.allowOnly("id", "revision", "mark", "intervals") })
    }
}
