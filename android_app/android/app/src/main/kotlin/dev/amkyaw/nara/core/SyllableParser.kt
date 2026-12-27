package dev.amkyaw.nara.core

/** Turns one Burmese syllable into `onset-medial-rhyme-tone`. */
object SyllableParser {

    class ParseError(val syllable: String) : Exception(syllable)

    private val ONSET = mapOf(
        'က' to "k", 'ခ' to "kʰ", 'ဂ' to "g", 'ဃ' to "g", 'င' to "ŋ",
        'စ' to "s", 'ဆ' to "sʰ", 'ဇ' to "z", 'ဈ' to "z", 'ည' to "ɲ", 'ဉ' to "ɲ",
        'ဋ' to "t", 'ဌ' to "tʰ", 'ဍ' to "d", 'ဎ' to "d", 'ဏ' to "n",
        'တ' to "t", 'ထ' to "tʰ", 'ဒ' to "d", 'ဓ' to "d", 'န' to "n",
        'ပ' to "p", 'ဖ' to "pʰ", 'ဗ' to "b", 'ဘ' to "b", 'မ' to "m",
        'ယ' to "j", 'ရ' to "j", 'လ' to "l", 'ဝ' to "w", 'သ' to "θ",
        'ဟ' to "h", 'ဠ' to "l", 'အ' to "ʔ",
    )
    private val VELAR_PAL = mapOf("k" to "tɕ", "kʰ" to "tɕʰ", "g" to "dʑ")
    private val ASPIRATE = mapOf(
        "m" to "m̥", "n" to "n̥", "ɲ" to "ɲ̥", "ŋ" to "ŋ̊",
        "l" to "l̥", "j" to "ʃ", "w" to "w̥",
    )

    private val INDEP_SYL = mapOf(
        'ဣ' to Triple("ʔ", "i", "ˀ"), 'ဤ' to Triple("ʔ", "i", "˧"),
        'ဥ' to Triple("ʔ", "u", "ˀ"), 'ဦ' to Triple("ʔ", "u", "˧"),
        'ဧ' to Triple("ʔ", "e", "˧"), 'ဩ' to Triple("ʔ", "ɔ", "˥"),
        'ဪ' to Triple("ʔ", "ɔ", "˧"),
    )
    private val V = mapOf(
        "" to ("a" to "ˀ"), "ာ" to ("a" to "˧"), "ိ" to ("i" to "ˀ"), "ီ" to ("i" to "˧"),
        "ု" to ("u" to "ˀ"), "ူ" to ("u" to "˧"), "ေ" to ("e" to "˧"), "ဲ" to ("ɛ" to "˥"),
        "ော" to ("ɔ" to "˥"), "ို" to ("o" to "˧"),
    )
    private const val F_K = "ကဂ"
    private const val F_S = "စဇ"
    private const val F_T = "တဒပဗဋဍသ"
    private const val F_N = "နမဏ"
    private const val F_NG = "င"
    private const val F_NY = "ဉ"

    private val RHYME_CLOSED = mapOf(
        ("" to "F_K") to "ɛʔ", ("" to "F_S") to "ɪʔ", ("" to "F_T") to "aʔ",
        ("ိ" to "F_T") to "eɪʔ", ("ု" to "F_T") to "oʊʔ", ("ွ" to "F_T") to "ʊʔ",
        ("ို" to "F_K") to "aɪʔ", ("ော" to "F_K") to "aʊʔ", ("ွ" to "F_S") to "ɪʔ",
        ("ိ" to "F_S") to "ɪʔ", ("ု" to "F_S") to "ʊʔ", ("" to "F_NG") to "ɪɴ",
        ("" to "F_NY") to "ɪɴ", ("" to "F_N") to "aɴ", ("ာ" to "F_T") to "aʔ",
        ("ာ" to "F_N") to "aɴ", ("ေ" to "F_T") to "ɪʔ", ("ု" to "F_K") to "oʊʔ",
        ("ာ" to "F_NY") to "ɪɴ", ("ိ" to "F_K") to "eɪʔ", ("ိ" to "F_NG") to "eɪɴ",
        ("ို" to "F_N") to "aɪɴ", ("ိ" to "F_N") to "eɪɴ", ("ု" to "F_N") to "oʊɴ",
        ("ွ" to "F_N") to "ʊɴ", ("ို" to "F_NG") to "aɪɴ", ("ော" to "F_NG") to "aʊɴ",
    )

    private fun finalClass(c: Char): String? = when (c) {
        in F_K -> "F_K"
        in F_S -> "F_S"
        in F_T -> "F_T"
        in F_N -> "F_N"
        in F_NG -> "F_NG"
        in F_NY -> "F_NY"
        else -> null
    }

    private const val MEDIALS = "ျြွှ"
    private const val VOWELS = "ါာိီုူေဲ"
    private const val VOWEL_ORDER = "ေိီုူာဲ"

    fun parse(syllable: String): String {
        if (syllable.length == 1) {
            INDEP_SYL[syllable[0]]?.let { (o, r, t) -> return "$o-$r-$t" }
        }
        val n = syllable.length
        if (n == 0 || !MyanmarText.isConsonant(syllable[0])) throw ParseError(syllable)
        val base = syllable[0]
        var i = 1

        val meds = StringBuilder()
        while (i < n && syllable[i] in MEDIALS) { meds.append(syllable[i]); i++ }

        val vowels = StringBuilder()
        while (i < n && syllable[i] in VOWELS) { vowels.append(syllable[i]); i++ }

        var fin: Char? = null
        if (i + 1 < n && MyanmarText.isConsonant(syllable[i]) && syllable[i + 1] == '\u103A') {
            fin = syllable[i]
            i += 2
        }
        var anusvara = false
        if (i < n && syllable[i] == 'ံ') { anusvara = true; i++ }
        var dot1 = false
        if (i < n && syllable[i] == '့') { dot1 = true; i++ }
        var visarga = false
        if (i < n && syllable[i] == 'း') { visarga = true; i++ }
        var dot2 = false
        if (i < n && syllable[i] == '့') { dot2 = true; i++ }
        if (i != n) throw ParseError(syllable)

        val dot = dot1 || dot2
        var onset = ONSET[base] ?: throw ParseError(syllable)
        var medial = ""
        val medText = meds.toString()
        if (medText.contains('ှ')) onset = ASPIRATE[onset] ?: onset
        if (medText.contains('ျ') || medText.contains('ြ')) {
            when {
                VELAR_PAL.containsKey(onset) -> onset = VELAR_PAL.getValue(onset)
                onset == "ŋ" -> onset = "ɲ"
                onset == "ʃ" -> Unit
                onset == "j" -> Unit
                else -> medial = "j"
            }
        }
        var hasW = medText.contains('ွ')
        val vkey = vowels.toString().replace('ါ', 'ာ').toCharArray()
            .sortedBy { VOWEL_ORDER.indexOf(it) }.joinToString("")

        var rhyme: String
        var tone: String?
        if (fin != null || anusvara) {
            val fc = if (anusvara) "F_N" else finalClass(fin!!)
            when {
                fin != null && fin == 'ယ' -> {
                    rhyme = if (vkey == "ို") "o" else "ɛ"
                    tone = "˧"
                }
                fin != null && (fin == 'လ' || fin == 'ဟ') -> {
                    rhyme = (V[vkey] ?: throw ParseError(syllable)).first
                    tone = "˧"
                }
                fin != null && fin == 'ည' -> {
                    rhyme = if (vkey == "ေ") "ɛ" else "e"
                    tone = "˧"
                }
                fc != null -> {
                    val wkey = if (hasW && RHYME_CLOSED.containsKey("ွ" to fc) && vkey.isEmpty()) "ွ" else vkey
                    if (wkey == "ွ") hasW = false
                    rhyme = RHYME_CLOSED[wkey to fc] ?: throw ParseError(syllable)
                    if (base == 'ဝ' && vkey.isEmpty()) {
                        rhyme = when (rhyme) { "aʔ" -> "ʊʔ"; "aɴ" -> "ʊɴ"; else -> rhyme }
                    }
                    tone = if (rhyme.endsWith("ʔ")) null else "˧"
                }
                else -> throw ParseError(syllable)
            }
        } else {
            val entry = V[vkey] ?: throw ParseError(syllable)
            rhyme = entry.first
            tone = entry.second
        }

        if (tone != null) {
            if (visarga) tone = "˥" else if (dot) tone = "ˀ"
        }
        val parts = ArrayList<String>(4)
        parts.add(onset)
        if (hasW) medial = if (medial.isEmpty()) "w" else medial + "w"
        if (medial.isNotEmpty()) parts.add(medial)
        parts.add(rhyme)
        if (tone != null) parts.add(tone)
        return parts.joinToString("-")
    }
}
