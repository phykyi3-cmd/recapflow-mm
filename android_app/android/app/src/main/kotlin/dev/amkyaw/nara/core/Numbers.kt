package dev.amkyaw.nara.core

/** Spells out Burmese/ASCII numbers the way the reference frontend does. */
object Numbers {

    private val DIGITS = listOf("သုည", "တစ်", "နှစ်", "သုံး", "လေး", "ငါး", "ခြောက်", "ခုနစ်", "ရှစ်", "ကိုး")
    private val PLACES = mapOf(1 to "ဆယ်", 2 to "ရာ", 3 to "ထောင်", 4 to "သောင်း")
    private val CREAKY = mapOf("ဆယ်" to "ဆယ့်", "ရာ" to "ရာ့", "ထောင်" to "ထောင့်")

    private const val MY_DIGITS = "၀၁၂၃၄၅၆၇၈၉"
    private const val ASCII_DIGITS = "0123456789"

    private val WA_RUN = Regex("(?:[၀-၉]|ဝ(?![ါ-ှ]))+")
    private const val D = "[0-9၀-၉]"
    private val HAS_DIGIT = Regex(D)
    private val HAS_MY_DIGIT = Regex("[၀-၉]")
    private val MULTI_SPACE = Regex("[ \\t]{2,}")
    private val SPACE_BEFORE_PUNCT = Regex(" (?=[!?.,။၊])")
    // Android ICU-safe regex (no (?U) flag and no named capture groups for API < 26 compatibility).
    // Groups: 1=int, 2=frac, 3=k, 4=pct, 5=cur
    private val NUM = Regex(
        "($D{1,3}(?:,$D{3})+|$D+)(?:\\.($D+))?([kK](?![A-Za-z]))?(\\s?%)?(\\s?(?:Ks|KS|ks|MMK|mmk|Kyats?|kyats?)\\b)?",
    )

    private fun myToAscii(s: String): String = buildString(s.length) {
        for (c in s) {
            val i = MY_DIGITS.indexOf(c)
            append(if (i >= 0) ASCII_DIGITS[i] else c)
        }
    }

    private fun belowLakh(n: Int): String {
        val s = n.toString()
        val parts = ArrayList<Pair<Int, Int>>()
        for ((i, ch) in s.withIndex()) {
            val d = ch - '0'
            val place = s.length - 1 - i
            if (d != 0) parts.add(d to place)
        }
        val sb = StringBuilder()
        for ((j, part) in parts.withIndex()) {
            val (d, place) = part
            if (place == 0) { sb.append(DIGITS[d]); continue }
            var unit = PLACES.getValue(place)
            if (j < parts.size - 1) unit = CREAKY[unit] ?: unit
            val lead = if (d == 1 && place == 1 && j == 0) "" else DIGITS[d]
            sb.append(lead).append(unit)
        }
        return sb.toString()
    }

    fun numberWords(n: Long): String {
        if (n == 0L) return DIGITS[0]
        if (n < 100000) return belowLakh(n.toInt())
        val lakhs = n / 100000
        val rest = n % 100000
        return numberWords(lakhs) + "သိန်း" + (if (rest != 0L) belowLakh(rest.toInt()) else "")
    }

    private fun digitByDigit(s: String): String = s.map { DIGITS[it - '0'] }.joinToString(" ")

    private fun say(m: MatchResult): String {
        val intPart = m.groupValues[1]
        val raw = myToAscii(intPart).replace(",", "")
        val frac = m.groupValues[2].takeIf { it.isNotEmpty() }
        val hasK = m.groupValues[3].isNotEmpty()
        val hasPct = m.groupValues[4].isNotEmpty()
        val hasCur = m.groupValues[5].isNotEmpty()
        val out = StringBuilder()
        if ((raw.length > 1 && raw[0] == '0' && frac == null) || raw.length > 10) {
            out.append(digitByDigit(raw))
        } else {
            var n = raw.toLong()
            if (hasK) n *= 1000
            out.append(numberWords(n))
            if (frac != null) out.append(" ဒသမ ").append(digitByDigit(myToAscii(frac)))
        }
        if (hasPct) out.append(" ရာခိုင်နှုန်း")
        if (hasCur) out.append(" ကျပ်")
        return " $out "
    }

    fun verbalize(text: String): String {
        return try {
            if (!HAS_DIGIT.containsMatchIn(text)) return text
            var out = WA_RUN.replace(text) { m ->
                if (HAS_MY_DIGIT.containsMatchIn(m.value)) m.value.replace('ဝ', '၀') else m.value
            }
            out = NUM.replace(out) { say(it) }
            out = MULTI_SPACE.replace(out, " ")
            SPACE_BEFORE_PUNCT.replace(out, "").trim()
        } catch (_: Throwable) {
            text
        }
    }
}
