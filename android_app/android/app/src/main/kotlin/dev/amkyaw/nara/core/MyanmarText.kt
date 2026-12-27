package dev.amkyaw.nara.core

/**
 * Myanmar text normalisation and syllable segmentation.
 * Behaviour matches the reference frontend of Nara Mini v1.
 */
object MyanmarText {

    private val INDEP_TO_A = listOf(
        "ဣ" to "အိ", "ဤ" to "အီ", "ဥ" to "အု", "ဦ" to "အူ",
        "ဧ" to "အေ", "ဩ" to "အော", "ဪ" to "အော်",
    )
    private val STACK = Regex("([\u1000-\u1021])\u1039")
    private val LATIN_RUN = Regex("[A-Za-z][A-Za-z']*")

    val TAIL_CHARS: Set<Char> = setOf(
        'ါ', 'ာ', 'ိ', 'ီ', 'ု', 'ူ', 'ေ', 'ဲ', 'ံ', '့', 'း', '်', 'ျ', 'ြ', 'ွ', 'ှ', '\ue001',
    )

    fun isConsonant(c: Char): Boolean = c in '\u1000'..'\u1021'

    fun isIndependent(c: Char): Boolean =
        c in '\u1023'..'\u1027' || c == '\u1029' || c == '\u102A'

    fun normalize(input: String): String {
        var text = input.replace("\u200b", "").replace("\ufeff", "")
        text = text.replace("့်", "့်")
        text = text.replace("သြော်", "ဪ").replace("သြ", "ဩ")
        for ((from, to) in INDEP_TO_A) text = text.replace(from, to)
        text = text.replace("င်္", "င်")
        text = STACK.replace(text, "\$1်")
        text = text.replace("ဿ", "သ်သ")
        text = text.replace("၎င်း", "လည်းကောင်း")
        text = text.replace("၌", "နှိုက်").replace("၍", "ရွေ့").replace("၏", "အိ")
        return text
    }

    fun splitSyllables(text: String): List<String> {
        val out = ArrayList<String>()
        val cur = StringBuilder()
        var i = 0
        val n = text.length
        while (i < n) {
            val ch = text[i]
            if (isConsonant(ch) || isIndependent(ch)) {
                val isFinal = i + 1 < n && text[i + 1] == '\u103A'
                if (cur.isNotEmpty() && !isFinal) {
                    out.add(cur.toString())
                    cur.setLength(0)
                    cur.append(ch)
                } else {
                    cur.append(ch)
                }
                i++
            } else if (ch in TAIL_CHARS) {
                cur.append(ch)
                i++
            } else {
                if (cur.isNotEmpty()) {
                    out.add(cur.toString())
                    cur.setLength(0)
                }
                val match = LATIN_RUN.find(text, i)
                if (match != null && match.range.first == i) {
                    out.add(match.value)
                    i = match.range.last + 1
                } else {
                    out.add(ch.toString())
                    i++
                }
            }
        }
        if (cur.isNotEmpty()) out.add(cur.toString())
        return out
    }
}
