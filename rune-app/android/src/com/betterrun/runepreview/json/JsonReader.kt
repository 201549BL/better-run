package com.betterrun.runepreview.json

// Each of these throws a JsonError that names the field.

internal fun JsonObject.string(name: String): String = field<JsonString>(name, "a text").value
internal fun JsonObject.boolean(name: String): Boolean = field<JsonBoolean>(name, "true or false").value
internal fun JsonObject.number(name: String): Double = field<JsonNumber>(name, "a number").value

internal fun JsonObject.integer(name: String): Int {
    val value = number(name)
    return value.toInt().takeIf { it.toDouble() == value } ?: throw JsonError("should be a whole number", name)
}

internal fun <T> JsonObject.nested(name: String, read: (JsonObject) -> T): T {
    val value = field<JsonObject>(name, "an object")
    return inside(name) { read(value) }
}

internal fun <T> JsonObject.objects(name: String, read: (JsonObject) -> T): List<T> {
    val items = field<JsonArray>(name, "a list").items
    return inside(name) {
        items.mapIndexed { index, item ->
            inside("[$index]") { read(item as? JsonObject ?: throw JsonError("should be an object")) }
        }
    }
}

/** Null when the field is missing or null: `value.optional("run", JsonObject::string)`. */
internal fun <T> JsonObject.optional(name: String, read: JsonObject.(String) -> T): T? =
    if (fields[name] == null || fields[name] == JsonNull) null else read(name)

/** Refuses a field that isn't one of [names]. */
internal fun JsonObject.allowOnly(vararg names: String) {
    fields.keys.firstOrNull { it !in names }?.let { throw JsonError("isn't a known field", it) }
}

private inline fun <reified T : JsonValue> JsonObject.field(name: String, expected: String): T {
    val value = fields[name] ?: throw JsonError("is missing", name)
    return value as? T ?: throw JsonError("should be $expected", name)
}

private inline fun <T> inside(name: String, read: () -> T): T = try {
    read()
} catch (error: JsonError) {
    throw error.inside(name)
}
