package com.spokenmargins.core.voices

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.cancellation.CancellationException

/** A voice model that can be downloaded, as the catalog describes it. */
internal typealias VoiceModel = SpeechRules.CatalogVoice

internal sealed interface Download {
    data class Running(val fraction: Float) : Download
    data class Failed(val message: String) : Download
}

/**
 * The downloaded voices on this phone, under `voices/<id>/<version>`. A voice appears only once every file has its
 * listed size and checksum; until then it sits in `voices/.staging`, where a stopped download is picked up again.
 */
internal class VoiceStore(
    private val root: File,
    private val http: OkHttpClient = OkHttpClient(),
    private val httpsOnly: Boolean = true,
    /** Kokoro's dictionaries are turned into the table its front end searches, once. */
    private val prepare: suspend (id: String, folder: File) -> Unit = { id, folder ->
        if (id == KOKORO) SpeechRules.prepareKokoro(folder.path)
    },
) {
    private val state = MutableStateFlow<Map<String, Download>>(emptyMap())
    val downloads: StateFlow<Map<String, Download>> = state

    /** Bumped when a voice is installed or removed, so lists are rebuilt. */
    private val changes = MutableStateFlow(0)
    val installs: StateFlow<Int> = changes

    private val locks = ConcurrentHashMap<String, Mutex>()

    fun installed(voice: VoiceModel): File? = File(root, "${voice.id}/${voice.version}").takeIf { File(it, COMPLETE).isFile }

    suspend fun install(voice: VoiceModel) = locks.getOrPut(voice.id) { Mutex() }.withLock {
        withContext(Dispatchers.IO) {
            if (installed(voice) != null) return@withContext
            val staging = File(root, ".staging/${voice.id}/${voice.version}")
            try {
                staging.mkdirs()
                val total = voice.files.sumOf { it.byteCount }.coerceAtLeast(1)
                val missing = total - voice.files.sumOf { onDisk(File(staging, it.path), it.byteCount) }
                if (root.usableSpace < missing + SPARE_BYTES) {
                    throw IOException("There isn't room for this voice. It needs ${missing / 1_000_000} MB free.")
                }
                var done = 0L
                fun report(extra: Long) = state.update { it + (voice.id to Download.Running(((done + extra).toFloat() / total).coerceIn(0f, 1f))) }
                report(0)
                for (file in voice.files) {
                    currentCoroutineContext().ensureActive()
                    fetch(file, resolve(staging, file.path), ::report)
                    done += file.byteCount
                }
                report(0)
                prepare(voice.id, staging)
                File(staging, COMPLETE).writeText(voice.version)
                val into = File(root, "${voice.id}/${voice.version}")
                File(root, voice.id).deleteRecursively()
                into.parentFile!!.mkdirs()
                if (!staging.renameTo(into)) throw IOException("The downloaded voice couldn't be moved into place.")
                state.update { it - voice.id }
                changes.update { it + 1 }
            } catch (e: CancellationException) {
                state.update { it - voice.id }
                throw e
            } catch (e: Exception) {
                state.update { it + (voice.id to Download.Failed(e.message ?: "The download failed.")) }
                throw e
            }
        }
    }

    suspend fun remove(voice: VoiceModel) = locks.getOrPut(voice.id) { Mutex() }.withLock {
        withContext(Dispatchers.IO) {
            File(root, voice.id).deleteRecursively()
            File(root, ".staging/${voice.id}").deleteRecursively()
            state.update { it - voice.id }
            changes.update { it + 1 }
        }
    }

    private fun resolve(folder: File, path: String): File {
        val file = File(folder, path)
        require(file.canonicalPath.startsWith(folder.canonicalPath + File.separator)) { "A voice file outside its folder: $path" }
        return file
    }

    private fun onDisk(file: File, size: Long): Long =
        if (file.isFile) size else File(file.path + PART).length().coerceAtMost(size)

    private suspend fun fetch(spec: SpeechRules.CatalogFile, into: File, report: (Long) -> Unit) {
        if (into.isFile && into.length() == spec.byteCount && sha256(into) == spec.sha256) return
        into.parentFile!!.mkdirs()
        spec.content?.let { content ->
            into.writeText(content)
            if (sha256(into) != spec.sha256) throw IOException("${into.name} didn't match its checksum.")
            return
        }
        var failure: IOException = IOException("${into.name} has nowhere to download from.")
        for (source in spec.sources) {
            try {
                return fetchFrom(source, spec, into, report)
            } catch (e: IOException) {
                failure = e
            }
        }
        throw failure
    }

    private suspend fun fetchFrom(source: String, spec: SpeechRules.CatalogFile, into: File, report: (Long) -> Unit) {
        if (httpsOnly && !source.startsWith("https://")) throw IOException("A voice is only downloaded over HTTPS.")
        val part = File(into.path + PART)
        if (part.length() > spec.byteCount) part.delete()
        var have = part.length()
        if (have < spec.byteCount) {
            val request = Request.Builder().url(source).apply { if (have > 0) header("Range", "bytes=$have-") }.build()
            http.newCall(request).execute().use { response ->
                if (!response.isSuccessful) throw IOException("The server answered ${response.code}.")
                // A server that ignores the range sends the whole file again.
                val resumed = response.code == 206 && response.header("Content-Range")?.startsWith("bytes $have-") == true
                if (response.code == 206 && !resumed) throw IOException("The server resumed at the wrong place.")
                if (!resumed) have = 0
                FileOutputStream(part, resumed).use { out ->
                    val input = response.body.byteStream()
                    val buffer = ByteArray(1 shl 16)
                    var reported = have
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val read = input.read(buffer)
                        if (read < 0) break
                        have += read
                        if (have > spec.byteCount) break
                        out.write(buffer, 0, read)
                        if (have - reported >= 1_000_000) {
                            reported = have
                            report(have)
                        }
                    }
                }
            }
        }
        if (have < spec.byteCount) throw IOException("The download stopped early.")
        if (have > spec.byteCount || sha256(part) != spec.sha256) {
            part.delete()
            throw IOException("${into.name} didn't match its checksum.")
        }
        into.delete()
        if (!part.renameTo(into)) throw IOException("${into.name} couldn't be saved.")
    }

    companion object {
        const val SUPERTONIC = "supertonic-3-int8"
        const val KOKORO = "kokoro-82m-onnx"
        private const val COMPLETE = ".complete"
        private const val PART = ".part"
        private const val SPARE_BYTES = 50_000_000L

        fun sha256(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(1 shl 16)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    digest.update(buffer, 0, read)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        @Volatile
        private var shared: VoiceStore? = null

        /** One per process, so the download worker and the engine see the same progress. */
        fun shared(filesDir: File): VoiceStore = shared ?: synchronized(this) {
            shared ?: VoiceStore(File(filesDir, "voices")).also { shared = it }
        }

        /** The voices that can be downloaded: the iPhone's Supertonic entry, and Kokoro's ONNX build. */
        suspend fun catalog(read: (String) -> String): List<VoiceModel> =
            (SpeechRules.catalog(read("catalog-snapshot.json")) + SpeechRules.catalog(read("android-voices.json")))
                .filter { it.id == SUPERTONIC || it.id == KOKORO }
    }
}
