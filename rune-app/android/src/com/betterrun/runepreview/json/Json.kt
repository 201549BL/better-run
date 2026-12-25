package com.betterrun.runepreview.json

import kotlin.math.abs
import kotlin.math.floor

/** Objects are equal when their fields are, whatever the order. */
internal sealed interface JsonValue {
    fun encode(): String = buildString { write(this@JsonValue, indent = null) }

    /** With line breaks, for a file that a person may open. */
    fun encodeForReading(): String = buildString { write(this@JsonValue, indent = "") }
}

internal data object JsonNull : JsonValue
internal data class JsonBoolean(val value: Boolean) : JsonValue
internal data class JsonString(val value: String) : JsonValue
internal data class JsonArray(val items: List<JsonValue>) : JsonValue

/** JSON can't write infinity or NaN. A whole number is exact up to 2^53. */
internal data class JsonNumber(val value: Double) : JsonValue {
    init {
        if (!value.isFinite()) throw JsonError("a number must be finite")
    }
}

internal data class JsonObject(val fields: Map<String, JsonValue>) : JsonValue {
    /** Leaves out the fields without a value. */
    constructor(vararg fields: Pair<String, JsonValue?>) :
        this(buildMap { for ((name, value) in fields) if (value != null) put(name, value) })
}

/** What is wrong with some JSON, and in which field. */
internal class JsonError(val problem: String, val field: String = "") :
    Exception(if (field.isEmpty()) problem else "$field: $problem") {
    /** The same problem, seen from the object or array around it. */
    fun inside(outer: String) = JsonError(problem, if (field.isEmpty() || field.startsWith("[")) outer + field else "$outer.$field")
}

private const val EXACT_WHOLE_NUMBERS = 9_007_199_254_740_992.0

/** [indent] is the space before this value's line, or null to write everything on one line. */
private fun StringBuilder.write(value: JsonValue, indent: String?) {
    when (value) {
        JsonNull -> append("null")
        is JsonBoolean -> append(value.value)
        is JsonNumber -> {
            val whole = value.value == floor(value.value) && abs(value.value) <= EXACT_WHOLE_NUMBERS
            if (whole) append(value.value.toLong()) else append(value.value)
        }
        is JsonString -> write(value.value)
        is JsonArray -> list('[', value.items, ']', indent) { item, inner -> write(item, inner) }
        is JsonObject -> list('{', value.fields.entries, '}', indent) { (name, field), inner ->
            write(name)
            append(if (indent == null) ":" else ": ")
            write(field, inner)
        }
    }
}

private fun <T> StringBuilder.list(start: Char, entries: Collection<T>, end: Char, indent: String?, write: (T, String?) -> Unit) {
    val inner = indent?.plus("  ")
    append(start)
    entries.forEachIndexed { index, entry ->
        if (index > 0) append(',')
        if (inner != null) append('\n').append(inner)
        write(entry, inner)
    }
    if (indent != null && entries.isNotEmpty()) append('\n').append(indent)
    append(end)
}

private fun StringBuilder.write(text: String) {
    append('"')
    for (character in text) when {
        character == '"' || character == '\\' -> append('\\').append(character)
        character < ' ' -> append("\\u").append(character.code.toString(16).padStart(4, '0'))
        else -> append(character)
    }
    append('"')
}
