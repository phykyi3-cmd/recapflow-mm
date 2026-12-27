package dev.amkyaw.nara.core

/** Builds a [Phonemizer] from the bundled rule files. */
object NaraRules {

    fun load(readBytes: (String) -> ByteArray): Phonemizer {
        val lexicon = PhonemeG2p.loadLexicon(readBytes("lexicon_exceptions.tsv").toString(Charsets.UTF_8))
        val (voicing, schwa) = PhonemeG2p.loadMined(readBytes("mined_rules.tsv").toString(Charsets.UTF_8))
        val english = EnglishG2p(loadEnglish(readBytes("en_dict.tsv").toString(Charsets.UTF_8)))
        return Phonemizer(PhonemeG2p(lexicon, voicing, schwa), english)
    }

    private fun loadEnglish(raw: String): Map<String, String> {
        val out = HashMap<String, String>(140_000)
        for (line in raw.lineSequence()) {
            if (line.isEmpty()) continue
            val tab = line.indexOf('\t')
            if (tab <= 0) continue
            out[line.substring(0, tab)] = line.substring(tab + 1)
        }
        return out
    }
}
