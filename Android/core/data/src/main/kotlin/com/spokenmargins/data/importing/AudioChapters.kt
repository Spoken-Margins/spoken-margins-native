package com.spokenmargins.data.importing

import java.io.File
import java.io.RandomAccessFile

/**
 * The chapters an audiobook carries, which iPhone reads with AVFoundation and Android has no reader for: an MP4's
 * chapter track (what Apple's tools write) or its `chpl` list, and an MP3's ID3 `CHAP` frames. A file that says
 * something impossible has no chapters; it is still added.
 */
internal object AudioChapters {
    private data class Mark(val title: String, val startMs: Long, val endMs: Long?)

    private const val MOST = 2_000
    private const val LARGEST_TABLE = 8 * 1024 * 1024

    fun read(file: File, durationMs: Long): List<AudioChapter> = runCatching {
        RandomAccessFile(file, "r").use { input ->
            val head = ByteArray(10)
            input.readFully(head)
            val marks = if (String(head, 0, 3, Charsets.ISO_8859_1) == "ID3") id3(input, head) else mp4(input)
            chapters(marks, durationMs)
        }
    }.getOrDefault(emptyList())

    private fun chapters(marks: List<Mark>, durationMs: Long): List<AudioChapter> {
        val ordered = marks.filter { it.startMs in 0 until durationMs }.sortedBy { it.startMs }
        return ordered.mapIndexed { index, mark ->
            val next = ordered.getOrNull(index + 1)?.startMs ?: durationMs
            val end = mark.endMs?.takeIf { it > mark.startMs && it <= durationMs } ?: next
            AudioChapter(mark.title.trim().ifEmpty { "Chapter ${index + 1}" }, mark.startMs, end)
        }
    }

    // MARK: MP3

    private fun id3(input: RandomAccessFile, head: ByteArray): List<Mark> {
        val version = head[3].toInt()
        if (version != 3 && version != 4) return emptyList()
        val size = synchsafe(head, 6)
        if (size > LARGEST_TABLE * 2 || size > input.length() - 10) return emptyList()
        val tag = ByteArray(size).also { input.readFully(it) }
        // An extended header sits before the frames.
        var start = 0
        if (head[5].toInt() and 0x40 != 0) start = if (version == 4) synchsafe(tag, 0) else int(tag, 0) + 4
        return frames(tag, start, tag.size, version).filter { it.first == "CHAP" }.take(MOST).mapNotNull { (_, from, to) ->
            var at = from
            while (at < to && tag[at] != 0.toByte()) at++
            at++
            if (at + 16 > to) return@mapNotNull null
            val title = frames(tag, at + 16, to, version).firstOrNull { it.first == "TIT2" }
                ?.let { (_, textFrom, textTo) -> text(tag, textFrom, textTo) }.orEmpty()
            Mark(title, unsigned(tag, at), unsigned(tag, at + 4))
        }
    }

    private fun frames(tag: ByteArray, from: Int, to: Int, version: Int): List<Triple<String, Int, Int>> {
        val found = mutableListOf<Triple<String, Int, Int>>()
        var at = from
        while (at + 10 <= to && tag[at] != 0.toByte() && found.size < MOST * 2) {
            val size = if (version == 4) synchsafe(tag, at + 4) else int(tag, at + 4)
            if (size < 0 || size > to - at - 10) break
            found += Triple(String(tag, at, 4, Charsets.ISO_8859_1), at + 10, at + 10 + size)
            at += 10 + size
        }
        return found
    }

    private fun text(bytes: ByteArray, from: Int, to: Int): String {
        if (to - from < 2) return ""
        val charset = when (bytes[from].toInt()) {
            1 -> Charsets.UTF_16
            2 -> Charsets.UTF_16BE
            3 -> Charsets.UTF_8
            else -> Charsets.ISO_8859_1
        }
        return String(bytes, from + 1, to - from - 1, charset).substringBefore('\u0000')
    }

    // MARK: MP4

    private data class Box(val type: String, val from: Long, val to: Long)

    private fun boxes(input: RandomAccessFile, from: Long, to: Long): List<Box> {
        val found = mutableListOf<Box>()
        var at = from
        while (at + 8 <= to && found.size < MOST) {
            input.seek(at)
            var size = input.readInt().toLong() and 0xffffffffL
            val type = ByteArray(4).also { input.readFully(it) }.toString(Charsets.ISO_8859_1)
            var header = 8L
            if (size == 1L) {
                size = input.readLong()
                header = 16L
            } else if (size == 0L) {
                size = to - at
            }
            if (size < header || size > to - at) break
            found += Box(type, at + header, at + size)
            at += size
        }
        return found
    }

    private fun child(input: RandomAccessFile, parent: Box, vararg path: String): Box? =
        path.fold(parent as Box?) { box, type -> box?.let { boxes(input, it.from, it.to).firstOrNull { c -> c.type == type } } }

    private fun body(input: RandomAccessFile, box: Box): ByteArray {
        require(box.to - box.from <= LARGEST_TABLE)
        input.seek(box.from)
        return ByteArray((box.to - box.from).toInt()).also { input.readFully(it) }
    }

    private fun mp4(input: RandomAccessFile): List<Mark> {
        val movie = boxes(input, 0, input.length()).firstOrNull { it.type == "moov" } ?: return emptyList()
        return chapterTrack(input, movie).ifEmpty { chapterList(input, movie) }
    }

    /** A text track another track points to with `tref/chap`: one sample per chapter, its title. */
    private fun chapterTrack(input: RandomAccessFile, movie: Box): List<Mark> {
        val tracks = boxes(input, movie.from, movie.to).filter { it.type == "trak" }
        val wanted = tracks.firstNotNullOfOrNull { track -> child(input, track, "tref", "chap")?.let { int(body(input, it), 0) } }
            ?: return emptyList()
        val track = tracks.firstOrNull { track ->
            val header = body(input, child(input, track, "tkhd") ?: return@firstOrNull false)
            int(header, if (header[0].toInt() == 1) 20 else 12) == wanted
        } ?: return emptyList()
        val media = child(input, track, "mdia") ?: return emptyList()
        val mediaHeader = body(input, child(input, media, "mdhd") ?: return emptyList())
        val timescale = unsigned(mediaHeader, if (mediaHeader[0].toInt() == 1) 20 else 12)
        val table = child(input, media, "minf", "stbl") ?: return emptyList()
        fun bytes(type: String) = child(input, table, type)?.let { body(input, it) }
        val times = bytes("stts") ?: return emptyList()
        val sizes = bytes("stsz") ?: return emptyList()
        val runs = bytes("stsc") ?: return emptyList()
        val narrow = bytes("stco")
        val wide = bytes("co64")
        val offsets = narrow ?: wide ?: return emptyList()

        val starts = mutableListOf<Long>()
        var time = 0L
        for (entry in 0 until int(times, 4)) {
            val count = int(times, 8 + entry * 8)
            val delta = unsigned(times, 12 + entry * 8)
            repeat(count.coerceIn(0, MOST - starts.size)) {
                starts += time
                time += delta
            }
        }
        val fixed = int(sizes, 4)
        val count = minOf(int(sizes, 8), starts.size)
        val marks = mutableListOf<Mark>()
        val chunks = int(offsets, 4)
        var sample = 0
        var run = 0
        for (chunk in 1..chunks) {
            while (run + 1 < int(runs, 4) && int(runs, 8 + (run + 1) * 12) <= chunk) run++
            var at = if (narrow != null) unsigned(offsets, 8 + (chunk - 1) * 4) else long(offsets, 8 + (chunk - 1) * 8)
            repeat(int(runs, 12 + run * 12).coerceIn(0, MOST)) {
                if (sample >= count || timescale <= 0) return marks
                val size = if (fixed > 0) fixed else int(sizes, 12 + sample * 4)
                input.seek(at)
                val length = input.readUnsignedShort()
                require(length <= size)
                val title = ByteArray(length).also { input.readFully(it) }
                val utf16 = length >= 2 && (title[0] == 0xFE.toByte() || title[0] == 0xFF.toByte())
                marks += Mark(String(title, if (utf16) Charsets.UTF_16 else Charsets.UTF_8), starts[sample] * 1_000 / timescale, null)
                at += size
                sample++
            }
        }
        return marks
    }

    /** Nero's list: a start in units of 100 nanoseconds and a title for each. */
    private fun chapterList(input: RandomAccessFile, movie: Box): List<Mark> {
        val list = body(input, child(input, movie, "udta", "chpl") ?: return emptyList())
        var at = if (list[0].toInt() == 1) 8 else 4
        val count = list[at++].toInt() and 0xff
        return (0 until count).map {
            val start = long(list, at) / 10_000
            val length = list[at + 8].toInt() and 0xff
            val title = String(list, at + 9, length, Charsets.UTF_8)
            at += 9 + length
            Mark(title, start, null)
        }
    }

    private fun int(bytes: ByteArray, at: Int): Int =
        (0..3).fold(0) { value, i -> (value shl 8) or (bytes[at + i].toInt() and 0xff) }

    private fun unsigned(bytes: ByteArray, at: Int): Long = int(bytes, at).toLong() and 0xffffffffL
    private fun long(bytes: ByteArray, at: Int): Long = (unsigned(bytes, at) shl 32) or unsigned(bytes, at + 4)
    private fun synchsafe(bytes: ByteArray, at: Int): Int =
        (0..3).fold(0) { value, i -> (value shl 7) or (bytes[at + i].toInt() and 0x7f) }
}
