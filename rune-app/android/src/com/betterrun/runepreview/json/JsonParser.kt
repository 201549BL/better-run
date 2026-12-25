package com.betterrun.runepreview.json

/**
 * Reads what RFC 8259 allows and nothing more. It allows a repeated field without saying which one counts, so
 * that is refused too.
 */
internal fun parseJson(text: String): JsonValue = JsonParser(text).document()

private class JsonParser(private val text: String) {
    private var at = 0
    private val next get() = text.getOrNull(at)

    fun document(): JsonValue {
        val value = value(depth = 0)
        skipSpace()
        if (at < text.length) fail("there is more after the end")
        return value
    }

    private fun value(depth: Int): JsonValue {
        if (depth > MAX_DEPTH) fail("it's nested too deeply")
        skipSpace()
        return when (next) {
            '{' -> fields(depth)
            '[' -> items(depth)
            '"' -> JsonString(string())
            't' -> word("true", JsonBoolean(true))
            'f' -> word("false", JsonBoolean(false))
            'n' -> word("null", JsonNull)
            else -> number()
        }
    }

    private fun fields(depth: Int): JsonObject {
        val fields = linkedMapOf<String, JsonValue>()
        list('}') {
            if (next != '"') fail("a field needs a name in quotes")
            val name = string()
            skipSpace()
            take(':')
            if (name in fields) fail("a field is repeated")
            fields[name] = value(depth + 1)
        }
        return JsonObject(fields)
    }

    private fun items(depth: Int): JsonArray {
        val items = mutableListOf<JsonValue>()
        list(']') { items.add(value(depth + 1)) }
        return JsonArray(items)
    }

    /** From the opening bracket to [end], with a comma between each two entries. */
    private fun list(end: Char, entry: () -> Unit) {
        at += 1
        skipSpace()
        if (next == end) {
            at += 1
            return
        }
        while (true) {
            skipSpace()
            entry()
            skipSpace()
            if (next == end) {
                at += 1
                return
            }
            take(',')
        }
    }

    private fun string(): String = buildString {
        take('"')
        while (true) {
            val character = next ?: fail("a text never ends")
            if (character < ' ') fail("a text has a control character")
            at += 1
            when (character) {
                '"' -> return@buildString
                '\\' -> append(escaped())
                else -> append(character)
            }
        }
    }

    private fun escaped(): Char {
        val character = next ?: fail("a text never ends")
        at += 1
        return when (character) {
            '"', '\\', '/' -> character
            'b' -> '\b'
            'f' -> '\u000c'
            'n' -> '\n'
            'r' -> '\r'
            't' -> '\t'
            'u' -> {
                val digits = text.substring(at, minOf(at + 4, text.length))
                if (!HEXADECIMAL.matches(digits)) fail("\\u needs four hexadecimal digits")
                at += 4
                digits.toInt(16).toChar()
            }
            else -> fail("a text has an unknown escape")
        }
    }

    private fun number(): JsonNumber {
        val digits = NUMBER.matchAt(text, at)?.value ?: fail("a value was expected")
        val value = digits.toDouble()
        if (!value.isFinite()) fail("a number is too large")
        at += digits.length
        return JsonNumber(value)
    }

    private fun word(word: String, value: JsonValue): JsonValue {
        if (!text.startsWith(word, at)) fail("a value was expected")
        at += word.length
        return value
    }

    private fun take(character: Char) {
        if (next != character) fail("'$character' was expected")
        at += 1
    }

    private fun skipSpace() {
        while (next == ' ' || next == '\n' || next == '\r' || next == '\t') at += 1
    }

    /** Says where and not what, because the text can be a runner's data. */
    private fun fail(problem: String): Nothing = throw JsonError("$problem, at character ${at + 1}")

    private companion object {
        /** Deeper than anything this app writes, and far from what would exhaust the stack. */
        const val MAX_DEPTH = 64
        val NUMBER = Regex("-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?")
        val HEXADECIMAL = Regex("[0-9a-fA-F]{4}")
    }
}
