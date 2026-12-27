package dev.amkyaw.nara.core

/**
 * Burmese grapheme-to-phoneme rules: syllable segmentation, parsing, lexicon
 * overrides and the mined voicing/schwa rules.
 */
class PhonemeG2p(
    val lexicon: Map<String, String>,
    val minedVoicing: Set<Pair<String, String>>,
    val minedSchwa: Set<Pair<String, String>>,
) {

    companion object {
        private val PUNCT = mapOf(
            "၊" to ",", "။" to ".", "," to ",", "." to ".", "?" to "?", "!" to "!", " " to " ",
        )
        private val MIDSYL = setOf('ါ', 'ာ', 'ိ', 'ီ', 'ု', 'ူ', 'ေ', 'ဲ', 'ံ', '့', 'း', '်', 'ျ', 'ြ', 'ွ', 'ှ')
        private val VOWEL_OR_FINAL = setOf('ါ', 'ာ', 'ိ', 'ီ', 'ု', 'ူ', 'ေ', 'ဲ', 'ံ', '့', 'း', '်')
        private val TONES = setOf("ˀ", "˥", "˧", "˩", "˨", "˦")
        private const val MARK = '\ue001'
        private val VOICE_MAP = mapOf(
            "k" to "g", "kʰ" to "g", "s" to "z", "sʰ" to "z", "t" to "d",
            "tʰ" to "d", "p" to "b", "pʰ" to "b", "tɕ" to "dʑ", "tɕʰ" to "dʑ", "θ" to "ð",
        )
        private val CLASSIFIERS = setOf(
            "ယောက်", "ခု", "ခါ", "နေ့", "ချက်", "ချောင်း", "လုံး", "ဖက်", "ကောင်", "ရက်",
            "မျိုး", "ပတ်", "ခေါက်", "စု", "ပါး", "စီး", "ဆူ", "ရွက်", "စောင်", "လက်", "ပင်",
            "အုပ်", "ထည်", "ခွန်း", "လှမ်း", "ဝိုင်း", "သျှူး", "ချောင်", "နာရီ", "မိနစ်", "လ",
            "နှစ်", "ကြိမ်", "ဦး", "ပုဒ်", "ခန်း", "တန်း",
        )
        private val LATIN_OR_IPA = Regex("[A-Za-zæðθŋʒɐ-ʯᵻˈˌː]")
        private val WORD_START = Regex("^[^\\W\\d]")

        fun loadLexicon(tsv: String): Map<String, String> {
            val lex = HashMap<String, String>()
            for (line in tsv.lineSequence()) {
                if (line.isBlank() || line.startsWith("#")) continue
                val cols = line.split("\t")
                if (cols.size < 2) continue
                val key = MyanmarText.normalize(cols[0]).replace("ော်", MARK.toString()).replace("ေါ်", MARK.toString())
                lex[key] = cols[1]
            }
            return lex
        }

        fun loadMined(tsv: String): Pair<Set<Pair<String, String>>, Set<Pair<String, String>>> {
            val voicing = HashSet<Pair<String, String>>()
            val schwa = HashSet<Pair<String, String>>()
            for (line in tsv.lineSequence()) {
                if (line.isBlank() || line.startsWith("#")) continue
                val cols = line.split("\t")
                if (cols.size < 3) continue
                val entry = cols[1] to cols[2]
                if (cols[0] == "voicing") voicing.add(entry) else schwa.add(entry)
            }
            return voicing to schwa
        }

        fun isLatinOrIpa(token: String): Boolean = LATIN_OR_IPA.containsMatchIn(token)

        private fun isEnglishToken(token: String): Boolean = !token.contains('-') && isLatinOrIpa(token)

        private fun isMinorSyllable(syl: String): Boolean =
            syl.isNotEmpty() && syl.none { it in VOWEL_OR_FINAL }

        private fun toSchwa(parse: String): String {
            var parts = parse.split("-")
            if (parts.size > 1 && parts.last() in TONES) parts = parts.dropLast(1)
            if (parts.size > 1) parts = parts.dropLast(1)
            return (parts + "ə").joinToString("-")
        }

        private fun titReduces(chunk: List<String>, i: Int): Boolean {
            val nxt = chunk[i + 1]
            if (nxt in CLASSIFIERS) return true
            if (i > 0) {
                val big = chunk[i - 1] to chunk[i]
                if (chunk.subList(i + 1, minOf(i + 3, chunk.size)) == listOf(big.first, big.second)) return false
                if (i >= 3 && chunk.subList(i - 3, i - 1) == listOf(big.first, big.second)) return false
                if (chunk[i - 1] == nxt) return false
            }
            return true
        }

        private fun applyMined(
            chunk: List<String>,
            parses: List<String?>,
            minedV: Set<Pair<String, String>>,
            minedS: Set<Pair<String, String>>,
        ): List<String?> {
            val out = parses.toMutableList()
            for (i in chunk.indices) {
                val p = out[i] ?: continue
                val syl = chunk[i]
                val parts = p.split("-").toMutableList()
                if (syl == "တစ်" && i + 1 < chunk.size && titReduces(chunk, i)) {
                    out[i] = "t-ə"
                    continue
                }
                if (i > 0 && (chunk[i - 1] to syl) in minedV && VOICE_MAP.containsKey(parts[0])) {
                    parts[0] = VOICE_MAP.getValue(parts[0])
                    out[i] = parts.joinToString("-")
                }
                if (i + 1 < chunk.size && (chunk[i + 1] to syl) in minedS) {
                    out[i] = parts[0] + "-ə"
                }
            }
            return out
        }
    }

    private val lexiconKeys: List<String> = lexicon.keys.sortedByDescending { it.length }

    /** Returns the phoneme token string plus the syllables that failed to parse. */
    fun g2p(input: String): Pair<String, List<String>> {
        var text = MyanmarText.normalize(input)
        text = text.replace("ော်", MARK.toString()).replace("ေါ်", MARK.toString())
        val out = ArrayList<String>()
        val errors = ArrayList<String>()

        fun flush(buf: String) {
            val syls = MyanmarText.splitSyllables(buf)
            val runsyl = ArrayList<String>()

            fun closeRun() {
                if (runsyl.isEmpty()) return
                val parses = ArrayList<String?>(runsyl.size)
                for (s in runsyl) {
                    try {
                        when {
                            s == MARK.toString() -> parses.add("ʔ-ɔ-˧")
                            s.contains(MARK) -> {
                                val p = SyllableParser.parse(s.replace(MARK.toString(), "ော"))
                                parses.add(p.replace(Regex("ɔ-˥$"), "ɔ-˧"))
                            }
                            else -> parses.add(SyllableParser.parse(s))
                        }
                    } catch (e: SyllableParser.ParseError) {
                        parses.add(null)
                        errors.add(s)
                    }
                }
                for (p in applyMined(runsyl, parses, minedVoicing, minedSchwa)) {
                    if (p != null) out.add(p)
                }
                runsyl.clear()
            }

            for (syl in syls) {
                val first = syl.firstOrNull()
                if ((first != null && (MyanmarText.isConsonant(first) || MyanmarText.isIndependent(first))) ||
                    syl.contains(MARK)
                ) {
                    runsyl.add(syl)
                } else {
                    closeRun()
                    val punct = PUNCT[syl]
                    when {
                        punct != null -> out.add(punct)
                        syl.isNotBlank() -> out.add(syl)
                        else -> out.add(" ")
                    }
                }
            }
            closeRun()
        }

        val buf = StringBuilder()
        var i = 0
        while (i < text.length) {
            var hit: String? = null
            for (k in lexiconKeys) {
                if (text.startsWith(k, i)) {
                    val j = i + k.length
                    if (j < text.length && text[j] in MIDSYL) continue
                    hit = k
                    break
                }
            }
            if (hit != null) {
                if (buf.isNotEmpty()) { flush(buf.toString()); buf.setLength(0) }
                out.add(lexicon.getValue(hit))
                i += hit.length
            } else {
                buf.append(text[i])
                i++
            }
        }
        if (buf.isNotEmpty()) flush(buf.toString())

        val merged = ArrayList<String>()
        for (idx in out.indices) {
            val tok = out[idx]
            if (tok == " ") {
                val nxt = out.subList(idx + 1, out.size).firstOrNull { it != " " }
                if (merged.isNotEmpty() && merged.last() !in setOf(",", ".", "?", "!") &&
                    !isEnglishToken(merged.last()) && (nxt == null || !isEnglishToken(nxt))
                ) {
                    merged.add(",")
                }
            } else if (tok in setOf(".", "?", "!", ",")) {
                if (merged.isNotEmpty() && merged.last() == ",") {
                    merged[merged.size - 1] = tok
                } else if (merged.isNotEmpty() && merged.last() in setOf(".", "?", "!")) {
                    if (tok != merged.last()) merged.add(tok)
                } else {
                    merged.add(tok)
                }
            } else {
                merged.add(tok)
            }
        }
        while (merged.isNotEmpty() && merged.last() == ",") merged.removeAt(merged.size - 1)
        while (merged.isNotEmpty() && merged.first() in setOf(",", ".", "?", "!")) merged.removeAt(0)
        return merged.joinToString(" ") to errors
    }
}
