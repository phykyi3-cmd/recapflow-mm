package dev.amkyaw.nara.core

/** Burmese personal-name overrides for Latin-script names written in Burmese text. */
object Names {

    private val NAME_MAP = mapOf(
        "ma" to "ma→", "daw" to "dɔ→", "ko" to "ko→", "u" to "ʔu↗", "tin" to "tiɴ→",
        "shwe" to "ʃwe→", "aung" to "ʔaʊɴ→", "kyaw" to "ʧɔ→", "zaw" to "zɔ→", "hla" to "ʰla→",
        "htet" to "tʰɛʔ", "naing" to "naɪɴ→", "thu" to "θu→", "moe" to "mo↗", "myat" to "mjaʔ",
        "min" to "miɴ→", "nyunt" to "ɲʊɴ↓", "khin" to "kʰiɴ→", "mya" to "mja↗", "hnin" to "ʰniɴ→",
        "su" to "su→", "phyo" to "pʰjo↗", "htun" to "tʰʊɴ→", "tun" to "tʊɴ→", "oo" to "ʔu↗",
        "zin" to "ziɴ→", "thet" to "θɛʔ", "nay" to "ne→", "lin" to "liɴ→", "kaung" to "kaʊɴ→",
        "shein" to "ʃeɪɴ→", "hein" to "heɪɴ→", "myo" to "mjo↗", "thant" to "θaɴ↓", "san" to "saɴ↗",
        "win" to "wɪɴ→", "may" to "me→", "soe" to "so↗", "ye" to "jɛ↗", "wai" to "we→",
        "thida" to "θi→ də ɡa→",
    )
    private val AMBIG = setOf("win", "may", "san", "u", "so", "soe", "ye", "tin", "ma")
    private val NAMEWORD = Regex("\\b[A-Z][a-z]+\\b|\\bU\\b")

    fun replaceNames(text: String): String {
        val words = NAMEWORD.findAll(text).toList()
        val keep = HashSet<Int>()
        for ((i, m) in words.withIndex()) {
            val w = m.value.lowercase()
            if (!NAME_MAP.containsKey(w)) continue
            if (w in AMBIG) {
                val prevOk = i > 0 && NAME_MAP.containsKey(words[i - 1].value.lowercase()) &&
                    text.substring(words[i - 1].range.last + 1, m.range.first).trim().isEmpty()
                val nxtOk = i + 1 < words.size && NAME_MAP.containsKey(words[i + 1].value.lowercase()) &&
                    text.substring(m.range.last + 1, words[i + 1].range.first).trim().isEmpty()
                if (!(prevOk || nxtOk)) continue
            }
            keep.add(i)
        }
        val out = StringBuilder()
        var last = 0
        for ((i, m) in words.withIndex()) {
            if (i in keep) {
                out.append(text, last, m.range.first)
                out.append(NAME_MAP.getValue(m.value.lowercase()))
                last = m.range.last + 1
            }
        }
        out.append(text, last, text.length)
        return out.toString()
    }
}
