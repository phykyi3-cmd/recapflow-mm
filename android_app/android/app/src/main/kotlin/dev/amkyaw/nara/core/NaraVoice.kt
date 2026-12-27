package dev.amkyaw.nara.core

import kotlin.math.abs

/** One voice pack: vocabulary, style vectors and length-bin centres. */
class NaraVoice(
    val id: String,
    val sampleRate: Int,
    val vocab: Map<String, Int>,
    val centers: DoubleArray,
    val styles: Array<FloatArray>,
) {

    fun styleFor(tokenCount: Int): FloatArray {
        var best = 0
        var bestDistance = Double.MAX_VALUE
        for (i in centers.indices) {
            val d = abs(centers[i] - tokenCount)
            if (d < bestDistance) { bestDistance = d; best = i }
        }
        return styles[best]
    }

    fun tokenize(phonemes: String): IntArray {
        val out = ArrayList<Int>()
        for (c in phonemes) {
            val id = vocab[c.toString()] ?: continue
            out.add(id)
        }
        return out.toIntArray()
    }

    companion object {
        const val MAX_TOKENS = 508

        fun fromJson(id: String, text: String): NaraVoice {
            val root = JsonParser.parse(text)
            val vocabJson = root["vocab"] ?: error("voice.json has no vocab")
            val vocab = HashMap<String, Int>()
            for ((k, v) in (vocabJson as Json.Obj).map) vocab[k] = v.asInt
            val centers = (root["centers"] ?: error("voice.json has no centers")).asList.map { it.asDouble }.toDoubleArray()
            val styles = (root["styles"] ?: error("voice.json has no styles")).asList
                .map { row -> row.asList.map { it.asDouble.toFloat() }.toFloatArray() }
                .toTypedArray()
            val sampleRate = root["sample_rate"]?.asInt ?: 24000
            return NaraVoice(id, sampleRate, vocab, centers, styles)
        }
    }
}
