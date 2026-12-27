package dev.amkyaw.nara.core

/** Phoneme symbol tables for the model vocabulary. */
object CharMap {

    val CHAR: Map<String, String> = mapOf(
        "k" to "k", "g" to "ɡ", "ŋ" to "ŋ", "s" to "s", "z" to "z", "ɲ" to "ɲ",
        "t" to "t", "d" to "d", "n" to "n", "p" to "p", "b" to "b", "m" to "m",
        "j" to "j", "r" to "r", "l" to "l", "w" to "w", "θ" to "θ", "ð" to "ð",
        "h" to "h", "ʔ" to "ʔ", "ʃ" to "ʃ", "f" to "f",
        "kʰ" to "kʰ", "sʰ" to "sʰ", "tʰ" to "tʰ", "pʰ" to "pʰ",
        "tɕ" to "ʧ", "tɕʰ" to "ʧʰ", "dʑ" to "ʤ",
        "m̥" to "ʰm", "n̥" to "ʰn", "ɲ̥" to "ʰɲ", "ŋ̊" to "ʰŋ", "l̥" to "ʰl", "w̥" to "w",
        "a" to "a", "i" to "i", "u" to "u", "e" to "e", "ɛ" to "ɛ", "ɔ" to "ɔ",
        "o" to "o", "ə" to "ə", "ɴ" to "ɴ", "ʔfin" to "ʔ",
        "eɪ" to "A", "oʊ" to "O", "aɪ" to "I", "aʊ" to "W",
        "˧" to "→", "˥" to "↗", "ˀ" to "↓",
    )

    val RHYME_SPLIT: Map<String, List<String>> = mapOf(
        "ɪɴ" to listOf("i", "ɴ"), "aɴ" to listOf("a", "ɴ"), "eɪɴ" to listOf("A", "ɴ"),
        "oʊɴ" to listOf("O", "ɴ"), "ʊɴ" to listOf("u", "ɴ"), "aɪɴ" to listOf("I", "ɴ"),
        "aʊɴ" to listOf("W", "ɴ"), "ɪʔ" to listOf("i", "ʔ"), "ʊʔ" to listOf("u", "ʔ"),
        "aʔ" to listOf("a", "ʔ"), "ɛʔ" to listOf("ɛ", "ʔ"), "eɪʔ" to listOf("A", "ʔ"),
        "oʊʔ" to listOf("O", "ʔ"), "aɪʔ" to listOf("I", "ʔ"), "aʊʔ" to listOf("W", "ʔ"),
        "a" to listOf("a"), "i" to listOf("i"), "u" to listOf("u"), "e" to listOf("e"),
        "ɛ" to listOf("ɛ"), "ɔ" to listOf("ɔ"), "o" to listOf("o"), "ə" to listOf("ə"),
    )

    private val TONES = setOf("˧", "˥", "ˀ")

    /** `k-a-˧` -> `ka↗`; throws [NoSuchElementException] for unknown symbols. */
    fun sylToChars(syl: String): String {
        val parts = syl.split("-").filter { it.isNotEmpty() }
        if (parts.isEmpty()) throw NoSuchElementException("empty syllable")
        val tone = if (parts.last() in TONES) parts.last() else null
        val core = if (tone != null) parts.dropLast(1) else parts
        if (core.size < 2) {
            if (core.size == 1) {
                val single = core[0]
                val mapped = CHAR[single]
                if (mapped != null) {
                    return if (tone != null) mapped + CHAR.getValue(tone) else mapped
                }
            }
            throw NoSuchElementException("invalid syllable: $syl")
        }
        val onset = core.first()
        val meds = if (core.size > 2) core.subList(1, core.size - 1) else emptyList()
        val rhyme = core.last()
        val out = StringBuilder()
        out.append(CHAR.getValue(onset))
        for (m in meds) out.append(CHAR.getValue(m))
        val split = RHYME_SPLIT.getValue(rhyme)
        for (c in split) out.append(CHAR[c] ?: c)
        if (tone != null) out.append(CHAR.getValue(tone))
        return out.toString()
    }
}
