package dev.amkyaw.nara.core

import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/** Downloads and validates voice packs from a Hugging Face repository. */
class VoiceStore(
    private val root: File,
    private val repo: String = DEFAULT_REPO,
    private val token: String? = null,
) {

    fun dir(voice: String): File = File(root, voice)

    fun isReady(voice: String): Boolean = FILES.all { File(dir(voice), it).isFile && File(dir(voice), it).length() > 0 }

    fun installed(): List<String> = VOICES.filter { isReady(it) }

    fun ensure(voice: String, onProgress: (file: String, done: Long, total: Long) -> Unit = { _, _, _ -> }) {
        require(voice in VOICES) { "unknown voice '$voice'" }
        val folder = dir(voice)
        folder.mkdirs()
        for (name in FILES) {
            val target = File(folder, name)
            if (target.isFile && target.length() > 0) continue
            download("$base/onnx/$voice/$name", target, onProgress)
        }
    }

    fun delete(voice: String) {
        dir(voice).deleteRecursively()
    }

    private fun download(url: String, target: File, onProgress: (String, Long, Long) -> Unit) {
        val tmp = File(target.parentFile, target.name + ".part")
        var lastError: IOException? = null
        for (attempt in 0 until 3) {
            try {
                val connection = (URL(url).openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = true
                    connectTimeout = 20_000
                    readTimeout = 60_000
                    setRequestProperty("User-Agent", "nara-android/1.0")
                    if (!token.isNullOrBlank()) setRequestProperty("Authorization", "Bearer $token")
                }
                if (connection.responseCode !in 200..299) {
                    throw IOException("HTTP ${connection.responseCode} for ${target.name}")
                }
                val total = connection.contentLengthLong
                connection.inputStream.use { input ->
                    tmp.outputStream().buffered().use { output ->
                        val buffer = ByteArray(1 shl 16)
                        var done = 0L
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            output.write(buffer, 0, read)
                            done += read
                            onProgress(target.name, done, total)
                        }
                    }
                }
                if (total > 0 && tmp.length() != total) throw IOException("incomplete ${target.name}")
                if (!tmp.renameTo(target)) throw IOException("cannot move ${target.name}")
                return
            } catch (e: IOException) {
                lastError = e
                tmp.delete()
            }
        }
        throw lastError ?: IOException("download failed")
    }

    companion object {
        const val DEFAULT_REPO = "amkyawdev/nara-mini-v1-voices"
        val VOICES = listOf("shoon", "thazin", "ko-banyar", "htet-myat")
        val LABELS = mapOf(
            "shoon" to "Shoon", "thazin" to "Thazin",
            "ko-banyar" to "Ko Banyar", "htet-myat" to "Htet Myat",
        )
        val FILES = listOf("encoder.onnx", "decoder.onnx", "voice.json")
    }

    private val base: String get() = "https://huggingface.co/$repo/resolve/main"
}
