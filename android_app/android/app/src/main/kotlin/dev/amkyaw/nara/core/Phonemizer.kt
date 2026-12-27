package dev.amkyaw.nara.core

/** Burmese + English text to model phonemes. */
class Phonemizer(
    private val g2p: PhonemeG2p,
    private val english: EnglishG2p,
) {

    private val punctuation = setOf(",", ".", "?", "!")
    private val whitespace = Regex("\\s+")

    fun phonemize(text: String): String {
        val (phon, _) = g2p.g2p(text)
        val out = ArrayList<String>()
        for (token in phon.split(whitespace)) {
            if (token.isEmpty()) continue
            try {
                when {
                    token in punctuation -> out.add(token)
                    token.contains('-') -> out.add(CharMap.sylToChars(token))
                    CharMap.RHYME_SPLIT.containsKey(token) -> out.add(token)
                    PhonemeG2p.isLatinOrIpa(token) -> out.add(token)
                    token.first().isLetter() || token.first() == '_' -> out.add(CharMap.sylToChars(token))
                }
            } catch (e: NoSuchElementException) {
                // unknown symbol: drop the token, as the reference frontend does
            }
        }
        return out.joinToString(" ")
    }

    /** Full pipeline: number verbalisation, name overrides, English G2P, Burmese G2P. */
    fun phonemes(text: String, normalizeNumbers: Boolean = true): String {
        if (text.isBlank()) return ""
        val prepared = if (normalizeNumbers) Numbers.verbalize(text) else text
        return phonemize(english.toTokens(Names.replaceNames(prepared)))
    }
}
