package dev.amkyaw.nara.core

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import java.io.Closeable
import java.io.File
import java.nio.FloatBuffer
import java.nio.LongBuffer
import kotlin.math.max
import kotlin.math.roundToLong

/** ONNX speech engine for one Nara Mini v1 voice pack. */
class NaraEngine(
    val voiceDir: File,
    val voiceId: String,
    val phonemizer: Phonemizer,
    threads: Int = 4,
    val gapMs: Int = 200,
    val normalizeNumbers: Boolean = true,
) : Closeable {

    private val env: OrtEnvironment = OrtEnvironment.getEnvironment()
    private var encoder: OrtSession
    private var decoder: OrtSession
    private val voice: NaraVoice = NaraVoice.fromJson(
        voiceId,
        File(voiceDir, "voice.json").readText(Charsets.UTF_8),
    )
    val sampleRate: Int get() = voice.sampleRate
    private val gapSamples: Int = voice.sampleRate * gapMs / 1000

    init {
        val options = OrtSession.SessionOptions().apply {
            setIntraOpNumThreads(max(1, threads))
            setInterOpNumThreads(1)
            setCPUArenaAllocator(false)
            setMemoryPatternOptimization(false)
            setOptimizationLevel(OrtSession.SessionOptions.OptLevel.BASIC_OPT)
        }
        encoder = env.createSession(File(voiceDir, "encoder.onnx").absolutePath, options)
        decoder = env.createSession(File(voiceDir, "decoder.onnx").absolutePath, options)
    }

    fun phonemes(text: String): String = phonemizer.phonemes(text, normalizeNumbers)

    /** Synthesizes [text] and returns mono PCM in [-1, 1] at [sampleRate]. */
    @Synchronized
    fun synthesize(text: String, speed: Float = 1f): FloatArray {
        require(text.isNotBlank()) { "text must contain speech" }
        val pieces = splitSpeech(text)
        require(pieces.isNotEmpty()) { "text must contain speech" }
        var total = 0
        val rendered = ArrayList<FloatArray>(pieces.size)
        for (piece in pieces) {
            val ph = phonemizer.phonemes(piece, normalizeNumbers)
            if (voice.tokenize(ph).isEmpty()) continue
            val audio = synthesizePiece(piece, speed)
            if (rendered.isNotEmpty()) {
                rendered.add(FloatArray(gapSamples))
                total += gapSamples
            }
            rendered.add(audio)
            total += audio.size
        }
        if (rendered.isEmpty()) return FloatArray(max(2400, gapSamples))
        val out = FloatArray(total)
        var offset = 0
        for (chunk in rendered) {
            System.arraycopy(chunk, 0, out, offset, chunk.size)
            offset += chunk.size
        }
        for (i in out.indices) out[i] = out[i].coerceIn(-1f, 1f)
        return out
    }

    @Synchronized
    fun synthesizePiece(text: String, speed: Float = 1f): FloatArray {
        val rawTokens = voice.tokenize(phonemizer.phonemes(text, normalizeNumbers))
        require(rawTokens.isNotEmpty()) { "text produced no phonemes" }
        val tokens = if (rawTokens.size > NaraVoice.MAX_TOKENS) {
            rawTokens.copyOfRange(0, NaraVoice.MAX_TOKENS)
        } else {
            rawTokens
        }
        val style = voice.styleFor(tokens.size)

        val inputIds = LongArray(tokens.size + 2)
        for (i in tokens.indices) inputIds[i + 1] = tokens[i].toLong()
        val tokenTensor = OnnxTensor.createTensor(
            env, LongBuffer.wrap(inputIds), longArrayOf(1, inputIds.size.toLong()),
        )
        val styleTensor = OnnxTensor.createTensor(
            env, FloatBuffer.wrap(style), longArrayOf(1, style.size.toLong()),
        )

        var durations: LongArray
        var prosodyFrames: Int
        var prosodyChannels: Int
        var textChannels: Int
        var prosody: FloatArray
        var encoded: FloatArray
        encoder.run(mapOf("tokens" to tokenTensor, "style" to styleTensor)).use { result ->
            durations = (result.get("durations").get().value as Array<LongArray>)[0]
            if (speed != 1f && speed > 0f) {
                val scaled = LongArray(durations.size)
                for (i in durations.indices) {
                    scaled[i] = max(1L, (durations[i] / speed.toDouble()).roundToLong())
                }
                durations = scaled
            }
            val prosodyTensor = result.get("prosody").get() as OnnxTensor
            val textTensor = result.get("text").get() as OnnxTensor
            val pShape = prosodyTensor.info.shape
            prosodyChannels = pShape[1].toInt()
            prosodyFrames = pShape[2].toInt()
            textChannels = textTensor.info.shape[1].toInt()
            prosody = readFloats(prosodyTensor, prosodyChannels * prosodyFrames)
            encoded = readFloats(textTensor, textChannels * prosodyFrames)
        }

        var totalFrames = 0L
        for (d in durations) totalFrames += d
        require(totalFrames in 1..20000) { "invalid predicted duration" }
        val frames = totalFrames.toInt()

        val expandedProsody = FloatArray(prosodyChannels * frames)
        val expandedText = FloatArray(textChannels * frames)
        expandFrames(prosody, prosodyChannels, prosodyFrames, durations, expandedProsody, frames)
        expandFrames(encoded, textChannels, prosodyFrames, durations, expandedText, frames)

        val prosodyTensor = OnnxTensor.createTensor(
            env, FloatBuffer.wrap(expandedProsody),
            longArrayOf(1, prosodyChannels.toLong(), frames.toLong()),
        )
        val textTensor = OnnxTensor.createTensor(
            env, FloatBuffer.wrap(expandedText),
            longArrayOf(1, textChannels.toLong(), frames.toLong()),
        )
        val audio = decoder.run(
            mapOf("prosody" to prosodyTensor, "text" to textTensor, "style" to styleTensor),
        ).use { result ->
            when (val value = (result.get(0) as OnnxTensor).value) {
                is FloatArray -> value.copyOf()
                is Array<*> -> when (val inner = value[0]) {
                    is FloatArray -> inner.copyOf()
                    is Array<*> -> (inner[0] as FloatArray).copyOf()
                    else -> error("unexpected decoder output")
                }
                else -> error("unexpected decoder output")
            }
        }
        tokenTensor.close()
        styleTensor.close()
        prosodyTensor.close()
        textTensor.close()
        require(audio.isNotEmpty()) { "the model produced invalid audio" }
        for (v in audio) require(v.isFinite()) { "the model produced invalid audio" }
        return audio
    }

    private fun readFloats(tensor: OnnxTensor, size: Int): FloatArray {
        val buffer = tensor.floatBuffer
        val out = FloatArray(size)
        buffer.get(out, 0, minOf(size, buffer.remaining()))
        return out
    }

    override fun close() {
        encoder.close()
        decoder.close()
    }

    companion object {
        const val MAX_PIECES = 140

        /**
         * Expands channels-first `[1, channels, frames]` tensor along the time axis by [durations]
         * into channels-first `[1, channels, totalFrames]` layout (matching ONNX decoder `[1, C, T]`).
         */
        fun expandFrames(
            src: FloatArray,
            channels: Int,
            frames: Int,
            durations: LongArray,
            dst: FloatArray,
            totalFrames: Int,
        ) {
            var frameOut = 0
            for (f in 0 until frames) {
                val repeat = durations[f].toInt()
                for (r in 0 until repeat) {
                    for (c in 0 until channels) {
                        dst[c * totalFrames + frameOut] = src[c * frames + f]
                    }
                    frameOut++
                }
            }
        }

        fun splitSpeech(text: String, limit: Int = MAX_PIECES): List<String> {
            val units = ArrayList<String>()
            val sentences = Regex("(?<=[။!?…\\n])\\s*").split(text)
            for (sentence in sentences) {
                for (clauseRaw in Regex("(?<=၊)\\s*").split(sentence)) {
                    var clause = clauseRaw
                    while (clause.length > limit) {
                        var cut = clause.lastIndexOf(' ', limit - 1)
                        if (cut <= 0) cut = limit
                        units.add(clause.substring(0, cut))
                        clause = clause.substring(cut).trim()
                    }
                    if (clause.isNotBlank()) units.add(clause.trim())
                }
            }
            val pieces = ArrayList<String>()
            var current = ""
            for (unit in units) {
                if (current.isNotEmpty() && current.length + 1 + unit.length > limit) {
                    pieces.add(current)
                    current = unit
                } else {
                    current = if (current.isEmpty()) unit else "$current $unit"
                }
            }
            if (current.isNotEmpty()) pieces.add(current)
            return pieces
        }
    }
}
