package dev.amkyaw.nara.core

/** English letter-to-sound using a bundled CMUdict table plus a letter fallback. */
class EnglishG2p(private val dictionary: Map<String, String>) {

    private val latinRun = Regex("[A-Za-z][A-Za-z'\\-. ]*[A-Za-z]|[A-Za-z]")

    fun toTokens(text: String): String {
        if (!text.any { it in 'A'..'Z' || it in 'a'..'z' }) return text
        val out = StringBuilder()
        var last = 0
        for (m in latinRun.findAll(text)) {
            out.append(text, last, m.range.first)
            out.append(pronounce(m.value))
            last = m.range.last + 1
        }
        out.append(text, last, text.length)
        return out.toString().replace(Regex(" {2,}"), " ").trim()
    }

    fun pronounce(text: String): String {
        val words = text.trim().split(WHITESPACE).filter { it.isNotEmpty() }
        if (words.isEmpty()) return " "
        return " " + words.joinToString(" ") { word(it) } + " "
    }

    private fun word(token: String): String {
        val cleaned = token.trim('.', ',', '\'', '-', ' ').lowercase()
        if (cleaned.isEmpty()) return ""
        return dictionary[cleaned] ?: letters(cleaned)
    }

    private fun letters(word: String): String {
        val sb = StringBuilder()
        var i = 0
        while (i < word.length) {
            val two = if (i + 1 < word.length) word.substring(i, i + 2) else ""
            val digraph = DIGRAPHS[two]
            if (digraph != null) {
                sb.append(digraph)
                i += 2
                continue
            }
            val c = word[i]
            if (c == 'e' && i == word.length - 1 && sb.isNotEmpty()) {
                i++
                continue
            }
            if (i + 2 < word.length && word[i + 1] == c && c in "bcdfglmnprst") {
                sb.append(LETTERS[c] ?: "")
                i += 2
                continue
            }
            sb.append(LETTERS[c] ?: "")
            i++
        }
        return sb.toString()
    }

    private companion object {
        val WHITESPACE = Regex("\\s+")
        val DIGRAPHS = mapOf(
            "sh" to "ʃ", "ch" to "ʧ", "th" to "θ", "ph" to "f", "wh" to "w",
            "ck" to "k", "ng" to "ŋ", "qu" to "kw", "ee" to "i", "oo" to "u",
            "ea" to "i", "ou" to "aʊ", "ai" to "eɪ", "ay" to "eɪ", "oa" to "oʊ",
            "oi" to "ɔɪ", "oy" to "ɔɪ", "ar" to "ɑɹ", "or" to "ɔɹ", "er" to "ɚ",
            "ir" to "ɜːɹ", "ur" to "ɜːɹ",
        )
        val LETTERS = mapOf(
            'a' to "æ", 'b' to "b", 'c' to "k", 'd' to "d", 'e' to "ɛ", 'f' to "f",
            'g' to "ɡ", 'h' to "h", 'i' to "ɪ", 'j' to "ʤ", 'k' to "k", 'l' to "l",
            'm' to "m", 'n' to "n", 'o' to "ɑ", 'p' to "p", 'q' to "k", 'r' to "ɹ",
            's' to "s", 't' to "t", 'u' to "ʌ", 'v' to "v", 'w' to "w", 'x' to "ks",
            'y' to "i", 'z' to "z",
        )
    }
}
