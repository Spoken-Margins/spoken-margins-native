package com.spokenmargins.data.library

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.MessageDigest

/**
 * Downloads one file, carrying on from a partial one when the server still has the same bytes (`If-Range`).
 * Throws [IOException] when the transfer should be tried again.
 */
class EpisodeFetch(private val client: OkHttpClient, private val folder: File) {
    /** [ok] is false when the server refused; the file then holds what it said instead, or nothing. */
    data class Result(val file: File, val ok: Boolean)

    suspend fun fetch(itemId: String, url: String, progress: suspend (bytes: Long, total: Long?) -> Unit): Result =
        withContext(Dispatchers.IO) {
            folder.mkdirs()
            val part = File(folder, name(itemId, url) + ".part")
            val tag = File(folder, part.name + ".etag")
            val request = Request.Builder().url(url)
            if (part.length() > 0 && tag.exists()) {
                request.header("Range", "bytes=${part.length()}-").header("If-Range", tag.readText())
            }
            client.newCall(request.build()).execute().use { response ->
                // The partial file is already at or past the end the server knows: start over next time.
                if (response.code == 416) {
                    discard(itemId, url)
                    throw IOException("The partial download no longer matches the file.")
                }
                if (response.code >= 500 || response.code == 429) throw IOException("HTTP ${response.code}")
                if (!response.isSuccessful) return@withContext Result(finished(part, url), ok = false)
                val resumed = response.code == 206
                val body = response.body
                val already = if (resumed) part.length() else 0L
                val total = body.contentLength().takeIf { it >= 0 }?.plus(already)
                // A weak tag can't prove the bytes are the same, so it can't resume.
                response.header("ETag")?.takeUnless { it.startsWith("W/") }?.let(tag::writeText) ?: tag.delete()
                var written = already
                var reported = written
                FileOutputStream(part, resumed).use { out ->
                    val source = body.byteStream()
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        ensureActive()
                        val read = source.read(buffer)
                        if (read < 0) break
                        out.write(buffer, 0, read)
                        written += read
                        if (written - reported >= REPORT_EVERY) {
                            reported = written
                            progress(written, total)
                        }
                    }
                }
                if (total != null && written < total) throw IOException("The download stopped early.")
                tag.delete()
                Result(finished(part, url), ok = true)
            }
        }

    fun discard(itemId: String, url: String) {
        val part = name(itemId, url) + ".part"
        File(folder, part).delete()
        File(folder, "$part.etag").delete()
    }

    /** Renames the partial file with the address's extension, which the player reads the format from. */
    private fun finished(part: File, url: String): File {
        val extension = url.substringBefore('?').substringAfterLast('/').substringAfterLast('.', "")
            .lowercase().takeIf { it in AUDIO_EXTENSIONS } ?: "mp3"
        val done = File(part.parentFile, part.name.removeSuffix(".part") + ".$extension")
        done.delete()
        if (!part.exists()) done.createNewFile() else if (!part.renameTo(done)) throw IOException("Couldn't keep the download.")
        return done
    }

    private fun name(itemId: String, url: String) = MessageDigest.getInstance("SHA-256")
        .digest("$itemId\n$url".toByteArray()).joinToString("") { "%02x".format(it) }.take(40)

    private companion object {
        const val REPORT_EVERY = 512L * 1024
        val AUDIO_EXTENSIONS = setOf("mp3", "m4a", "m4b", "mp4", "aac", "ogg", "opus", "wav", "flac")
    }
}
