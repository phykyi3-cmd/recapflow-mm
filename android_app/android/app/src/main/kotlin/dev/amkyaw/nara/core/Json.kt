package dev.amkyaw.nara.core

/** Minimal JSON reader: enough for `voice.json` and avoids an Android-only dependency. */
sealed class Json {
    data class Obj(val map: Map<String, Json>) : Json()
    data class Arr(val items: List<Json>) : Json()
    data class Num(val value: Double) : Json()
    data class Str(val value: String) : Json()
    data class Bool(val value: Boolean) : Json()
    object Null : Json()

    operator fun get(key: String): Json? = (this as? Obj)?.map?.get(key)
    operator fun get(index: Int): Json? = (this as? Arr)?.items?.getOrNull(index)

    val asString: String get() = (this as Str).value
    val asDouble: Double get() = (this as Num).value
    val asInt: Int get() = (this as Num).value.toInt()
    val asList: List<Json> get() = (this as Arr).items
}

object JsonParser {
    fun parse(text: String): Json {
        val p = Cursor(text)
        val value = p.value()
        p.skipWs()
        return value
    }

    private class Cursor(val s: String) {
        var i = 0

        fun skipWs() {
            while (i < s.length && s[i].isWhitespace()) i++
        }

        fun value(): Json {
            skipWs()
            return when (val c = s[i]) {
                '{' -> obj()
                '[' -> arr()
                '"' -> Json.Str(string())
                't' -> { expect("true"); Json.Bool(true) }
                'f' -> { expect("false"); Json.Bool(false) }
                'n' -> { expect("null"); Json.Null }
                else -> if (c == '-' || c.isDigit()) num() else error("unexpected '$c' at $i")
            }
        }

        private fun expect(word: String) {
            require(s.startsWith(word, i)) { "expected $word at $i" }
            i += word.length
        }

        private fun obj(): Json.Obj {
            i++
            val map = LinkedHashMap<String, Json>()
            skipWs()
            if (s[i] == '}') { i++; return Json.Obj(map) }
            while (true) {
                skipWs()
                val key = string()
                skipWs()
                require(s[i] == ':') { "expected ':' at $i" }
                i++
                map[key] = value()
                skipWs()
                when (s[i]) {
                    ',' -> i++
                    '}' -> { i++; return Json.Obj(map) }
                    else -> error("expected ',' or '}' at $i")
                }
            }
        }

        private fun arr(): Json.Arr {
            i++
            val items = ArrayList<Json>()
            skipWs()
            if (s[i] == ']') { i++; return Json.Arr(items) }
            while (true) {
                items.add(value())
                skipWs()
                when (s[i]) {
                    ',' -> i++
                    ']' -> { i++; return Json.Arr(items) }
                    else -> error("expected ',' or ']' at $i")
                }
            }
        }

        private fun string(): String {
            require(s[i] == '"') { "expected '\"' at $i" }
            i++
            val sb = StringBuilder()
            while (true) {
                val c = s[i++]
                when (c) {
                    '"' -> return sb.toString()
                    '\\' -> when (val e = s[i++]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> { sb.append(s.substring(i, i + 4).toInt(16).toChar()); i += 4 }
                        else -> sb.append(e)
                    }
                    else -> sb.append(c)
                }
            }
        }

        private fun num(): Json.Num {
            val start = i
            if (s[i] == '-') i++
            while (i < s.length && (s[i].isDigit() || s[i] == '.' || s[i] == 'e' || s[i] == 'E' || s[i] == '+' || s[i] == '-')) i++
            return Json.Num(s.substring(start, i).toDouble())
        }
    }
}
