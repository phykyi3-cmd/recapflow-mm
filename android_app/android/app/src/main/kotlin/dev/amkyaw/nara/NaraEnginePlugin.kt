package dev.amkyaw.nara

import android.content.Context
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import dev.amkyaw.nara.core.NaraEngine
import dev.amkyaw.nara.core.NaraRules
import dev.amkyaw.nara.core.Phonemizer
import dev.amkyaw.nara.core.VoiceStore
import dev.amkyaw.nara.core.WavWriter
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** Bridges the on-device Nara engine to Flutter. */
class NaraEnginePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    private var phonemizer: Phonemizer? = null
    private var store: VoiceStore? = null
    private var engine: NaraEngine? = null
    private var player: MediaPlayer? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "dev.amkyaw.nara/tts")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        engine?.close()
        engine = null
        player?.release()
        player = null
        worker.shutdown()
    }

    private fun describeError(t: Throwable): String {
        val root = t.cause ?: t
        val cls = root.javaClass.simpleName
        val msg = root.message ?: t.message ?: t.toString()
        return "$cls: $msg"
    }

    private fun store(): VoiceStore = store ?: VoiceStore(File(context.filesDir, "nara/voices")).also { store = it }

    private fun phonemizer(): Phonemizer = phonemizer ?: NaraRules.load { name ->
        context.assets.open("nara/$name").use { it.readBytes() }
    }.also { phonemizer = it }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "voices" -> result.success(voiceList())
                "initialize" -> initialize(call, result)
                "download" -> download(call, result)
                "deleteVoice" -> {
                    val voice = call.argument<String>("voice") ?: return result.error("bad_args", "voice required", null)
                    store().delete(voice)
                    if (engine?.voiceId == voice) {
                        engine?.close()
                        engine = null
                    }
                    result.success(true)
                }
                "phonemes" -> {
                    val text = call.argument<String>("text").orEmpty()
                    result.success(phonemizer().phonemes(text))
                }
                "synthesize" -> synthesize(call, result)
                "play" -> {
                    val path = call.argument<String>("path") ?: return result.error("bad_args", "path required", null)
                    result.success(play(path))
                }
                "pause" -> { player?.takeIf { it.isPlaying }?.pause(); result.success(true) }
                "resume" -> { player?.start(); result.success(true) }
                "stop" -> { stopPlayback(); result.success(true) }
                "status" -> result.success(playbackStatus())
                else -> result.notImplemented()
            }
        } catch (t: Throwable) {
            result.error("nara_error", describeError(t), null)
        }
    }

    private fun voiceList(): List<Map<String, Any>> = VoiceStore.VOICES.map { id ->
        mapOf(
            "id" to id,
            "label" to (VoiceStore.LABELS[id] ?: id),
            "ready" to store().isReady(id),
        )
    }

    private fun initialize(call: MethodCall, result: MethodChannel.Result) {
        val voice = call.argument<String>("voice") ?: VoiceStore.VOICES.first()
        val threads = call.argument<Int>("threads") ?: 2
        val normalizeNumbers = call.argument<Boolean>("normalizeNumbers") ?: true
        worker.execute {
            try {
                if (!store().isReady(voice)) throw IllegalStateException("voice '$voice' is not downloaded")
                if (engine?.voiceId != voice) {
                    engine?.close()
                    engine = NaraEngine(store().dir(voice), voice, phonemizer(), threads, normalizeNumbers = normalizeNumbers)
                }
                main.post { result.success(true) }
            } catch (t: Throwable) {
                main.post { result.error("nara_init", describeError(t), null) }
            }
        }
    }

    private fun download(call: MethodCall, result: MethodChannel.Result) {
        val voice = call.argument<String>("voice") ?: return result.error("bad_args", "voice required", null)
        worker.execute {
            try {
                var lastEmit = 0L
                store().ensure(voice) { file, done, total ->
                    val now = System.currentTimeMillis()
                    if (now - lastEmit >= 250L || (total > 0 && done >= total)) {
                        lastEmit = now
                        main.post {
                            channel.invokeMethod(
                                "downloadProgress",
                                mapOf("voice" to voice, "file" to file, "done" to done, "total" to total),
                            )
                        }
                    }
                }
                main.post { result.success(true) }
            } catch (t: Throwable) {
                main.post { result.error("nara_download", describeError(t), null) }
            }
        }
    }

    private fun synthesize(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("text").orEmpty()
        val speed = (call.argument<Double>("speed") ?: 1.0).toFloat()
        val voice = call.argument<String>("voice")
        worker.execute {
            try {
                if (voice != null && engine?.voiceId != voice) {
                    engine?.close()
                    engine = NaraEngine(store().dir(voice), voice, phonemizer(), 2)
                }
                val active = engine ?: throw IllegalStateException("engine is not initialized")
                val started = System.currentTimeMillis()
                val audio = active.synthesize(text, speed)
                val outDir = File(context.cacheDir, "nara").apply { mkdirs() }
                val file = File(outDir, "speech_${System.currentTimeMillis()}.wav")
                WavWriter.write(audio, active.sampleRate, file)
                val payload = mapOf(
                    "path" to file.absolutePath,
                    "durationMs" to (audio.size * 1000L / active.sampleRate),
                    "elapsedMs" to (System.currentTimeMillis() - started),
                    "phonemes" to active.phonemes(text),
                    "peaks" to peaks(audio, 160),
                )
                main.post { result.success(payload) }
            } catch (t: Throwable) {
                main.post { result.error("nara_synth", describeError(t), null) }
            }
        }
    }

    private fun peaks(samples: FloatArray, count: Int): List<Double> {
        if (samples.isEmpty()) return List(count) { 0.0 }
        val step = max(1, samples.size / count)
        return (0 until count).map { i ->
            val start = i * step
            val end = min(samples.size, start + step)
            var peak = 0f
            for (j in start until end) peak = max(peak, abs(samples[j]))
            peak.toDouble()
        }
    }

    private fun play(path: String): Boolean {
        stopPlayback()
        val media = MediaPlayer()
        media.setDataSource(path)
        media.setOnCompletionListener {
            channel.invokeMethod("playbackComplete", null)
        }
        media.prepare()
        media.start()
        player = media
        return true
    }

    private fun stopPlayback() {
        player?.let {
            try {
                if (it.isPlaying) it.stop()
            } catch (_: IllegalStateException) {
            }
            it.release()
        }
        player = null
    }

    private fun playbackStatus(): Map<String, Any> {
        val p = player ?: return mapOf("playing" to false, "positionMs" to 0, "durationMs" to 0)
        val playing = try { p.isPlaying } catch (_: IllegalStateException) { false }
        return mapOf(
            "playing" to playing,
            "positionMs" to (try { p.currentPosition } catch (_: IllegalStateException) { 0 }),
            "durationMs" to (try { p.duration } catch (_: IllegalStateException) { 0 }),
        )
    }
}
