package com.spokenmargins.core.voices

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.security.MessageDigest

/** Rendered chunks, so skipping back or hearing something again doesn't work the phone twice. */
internal class ChunkCache(private val folder: File, private val maxBytes: Long = 200_000_000) {
    class Entry(val sampleRate: Int, val pcm: ShortArray)

    private fun file(voice: String, text: String, pauseMs: Int): File {
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update("$VERSION\u001f$voice\u001f$pauseMs\u001f$text".toByteArray())
        return File(folder, digest.digest().joinToString("") { "%02x".format(it) })
    }

    fun has(voice: String, text: String, pauseMs: Int) = file(voice, text, pauseMs).isFile

    fun load(voice: String, text: String, pauseMs: Int): Entry? {
        val file = file(voice, text, pauseMs)
        if (!file.isFile) return null
        return runCatching {
            DataInputStream(file.inputStream().buffered()).use { input ->
                val rate = input.readInt()
                val count = input.readInt()
                require(count >= 0 && file.length() == 8L + count * 2L)
                val bytes = ByteArray(count * 2).also(input::readFully)
                file.setLastModified(System.currentTimeMillis())
                Entry(rate, ShortArray(count).also { ByteBuffer.wrap(bytes).asShortBuffer().get(it) })
            }
        }.getOrNull()
    }

    /** False when it couldn't be kept. A full disk doesn't stop the reading, so live narration doesn't ask. */
    fun save(voice: String, text: String, pauseMs: Int, entry: Entry): Boolean =
        runCatching {
            folder.mkdirs()
            val file = file(voice, text, pauseMs)
            val part = File(file.path + ".part")
            DataOutputStream(part.outputStream().buffered()).use { out ->
                out.writeInt(entry.sampleRate)
                out.writeInt(entry.pcm.size)
                val bytes = ByteBuffer.allocate(entry.pcm.size * 2).also { it.asShortBuffer().put(entry.pcm) }
                out.write(bytes.array())
            }
            val kept = part.renameTo(file)
            trim()
            kept
        }.getOrDefault(false)

    private fun trim() {
        val files = folder.listFiles().orEmpty()
        var total = files.sumOf { it.length() }
        for (file in files.sortedBy { it.lastModified() }) {
            if (total <= maxBytes) break
            total -= file.length()
            file.delete()
        }
    }

    private companion object {
        /** Changes when the audio a chunk makes changes. */
        const val VERSION = "1"
    }
}
