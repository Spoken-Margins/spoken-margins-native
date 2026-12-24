package com.spokenmargins.recording

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer

/**
 * The two containers a Margin's voice is kept in, both holding AAC-LC, 48 kHz, mono.
 *
 * While recording it is an ADTS stream: every frame carries its own header, so a file cut off by a dead battery or a
 * killed app still plays up to its last whole frame. An .m4a has its index at the front or end and is unreadable
 * without it, so it is only written once the recording is over. Every shipped iPhone build imports .m4a.
 */
object M4a {
    const val SAMPLE_RATE = 48_000
    const val SAMPLES_PER_FRAME = 1024
    private const val FREQUENCY_INDEX = 3

    fun durationMs(frames: Int): Long = frames * SAMPLES_PER_FRAME * 1000L / SAMPLE_RATE

    fun adts(frame: ByteArray): ByteArray {
        val length = frame.size + 7
        val header = byteArrayOf(
            0xFF.toByte(), 0xF1.toByte(),
            ((1 shl 6) or (FREQUENCY_INDEX shl 2)).toByte(),
            ((1 shl 6) or (length shr 11)).toByte(),
            (length shr 3).toByte(),
            (((length and 7) shl 5) or 0x1F).toByte(),
            0xFC.toByte(),
        )
        return header + frame
    }

    /** The whole frames of an ADTS file; a last frame that was cut off is left out. */
    fun framesFromAdts(file: File): List<ByteArray> {
        val bytes = file.readBytes()
        val frames = mutableListOf<ByteArray>()
        var at = 0
        while (at + 7 <= bytes.size) {
            if (bytes[at] != 0xFF.toByte() || bytes[at + 1].toInt() and 0xF0 != 0xF0) break
            val header = if (bytes[at + 1].toInt() and 1 == 1) 7 else 9
            val length = ((bytes[at + 3].toInt() and 3) shl 11) or
                ((bytes[at + 4].toInt() and 0xFF) shl 3) or ((bytes[at + 5].toInt() and 0xFF) shr 5)
            if (length <= header || at + length > bytes.size) break
            frames += bytes.copyOfRange(at + header, at + length)
            at += length
        }
        return frames
    }

    /** Writes [frames] as an .m4a, all at once: the old file or the new one is there, never half of one. */
    fun write(frames: List<ByteArray>, into: File) {
        require(frames.isNotEmpty()) { "no audio" }
        val ftyp = box("ftyp", "M4A ".ascii(), int(0), "M4A mp42isom".ascii())
        // The index's size doesn't depend on where the audio starts, so it is built once to measure it.
        val offset = ftyp.size + moov(frames, 0).size + 8
        into.parentFile?.mkdirs()
        val partial = File(into.path + ".partial")
        partial.outputStream().buffered().use { out ->
            out.write(ftyp)
            out.write(moov(frames, offset))
            out.write(int(8 + frames.sumOf { it.size }))
            out.write("mdat".ascii())
            frames.forEach(out::write)
        }
        check(partial.renameTo(into)) { "couldn't keep the recording" }
    }

    /** The frames of a file [write] made. */
    fun read(file: File): List<ByteArray> {
        val bytes = file.readBytes()
        val stsz = find(bytes, "moov", "trak", "mdia", "minf", "stbl", "stsz") ?: error("not a Margin recording")
        val stco = find(bytes, "moov", "trak", "mdia", "minf", "stbl", "stco") ?: error("not a Margin recording")
        val sizes = ByteBuffer.wrap(bytes, stsz.first + 4, stsz.second - 4)
        require(sizes.int == 0) { "not a Margin recording" }
        val count = sizes.int
        var at = ByteBuffer.wrap(bytes, stco.first + 8, 4).int
        return List(count) {
            val size = sizes.int
            bytes.copyOfRange(at, at + size).also { at += size }
        }
    }

    /** Drops everything after [atMs]. */
    fun trim(file: File, atMs: Long) {
        val frames = read(file)
        val keep = ((atMs * SAMPLE_RATE + 500L * SAMPLES_PER_FRAME) / (1000L * SAMPLES_PER_FRAME)).toInt()
        if (keep in 1 until frames.size) write(frames.take(keep), file)
    }

    /** The length an .m4a says it has, from any encoder; null when it isn't one. */
    fun durationMs(file: File): Long? = runCatching {
        RandomAccessFile(file, "r").use { input ->
            val moov = topLevel(input, "moov") ?: return null
            val mvhd = find(moov, "mvhd") ?: return null
            val buffer = ByteBuffer.wrap(moov, mvhd.first, mvhd.second)
            val long = buffer.get().toInt() == 1
            buffer.position(buffer.position() + 3 + if (long) 16 else 8)
            val scale = buffer.int.toLong() and 0xFFFFFFFFL
            val duration = if (long) buffer.long else buffer.int.toLong() and 0xFFFFFFFFL
            if (scale == 0L) null else duration * 1000 / scale
        }
    }.getOrNull()

    private fun topLevel(input: RandomAccessFile, name: String): ByteArray? {
        var at = 0L
        while (at + 8 <= input.length()) {
            input.seek(at)
            var size = input.readInt().toLong() and 0xFFFFFFFFL
            val type = ByteArray(4).also(input::readFully)
            var header = 8L
            if (size == 1L) { size = input.readLong(); header = 16 }
            if (size == 0L) size = input.length() - at
            if (size < header || at + size > input.length()) return null
            if (String(type, Charsets.US_ASCII) == name) {
                return ByteArray((size - header).toInt()).also { input.seek(at + header); input.readFully(it) }
            }
            at += size
        }
        return null
    }

    /** The offset and length of the body of the box at [path] within [bytes]. */
    private fun find(bytes: ByteArray, vararg path: String): Pair<Int, Int>? {
        var start = 0
        var end = bytes.size
        for (name in path) {
            var at = start
            var found = false
            while (!found && at + 8 <= end) {
                val size = ByteBuffer.wrap(bytes, at, 4).int
                if (size < 8 || at + size > end) return null
                if (String(bytes, at + 4, 4, Charsets.US_ASCII) == name) {
                    start = at + 8
                    end = at + size
                    found = true
                } else {
                    at += size
                }
            }
            if (!found) return null
        }
        return start to end - start
    }

    private fun moov(frames: List<ByteArray>, offset: Int): ByteArray {
        val samples = frames.size * SAMPLES_PER_FRAME
        val matrix = ints(0x00010000, 0, 0, 0, 0x00010000, 0, 0, 0, 0x40000000)
        val bitrate = (frames.sumOf { it.size } * 8L * SAMPLE_RATE / samples).toInt()
        val largest = frames.maxOf { it.size }
        val config = descriptor(5, byteArrayOf(0x11, 0x88.toByte()))
        val decoder = descriptor(
            4, byteArrayOf(0x40, 0x15, (largest shr 16).toByte(), (largest shr 8).toByte(), largest.toByte()) +
                int(bitrate) + int(bitrate) + config)
        val esds = full("esds", descriptor(3, byteArrayOf(0, 0, 0) + decoder + descriptor(6, byteArrayOf(2))))
        val mp4a = box(
            "mp4a", ByteArray(6), short(1), ByteArray(8), short(1), short(16), ByteArray(4),
            int(SAMPLE_RATE shl 16), esds)
        val stbl = box(
            "stbl",
            full("stsd", int(1), mp4a),
            full("stts", ints(1, frames.size, SAMPLES_PER_FRAME)),
            full("stsc", ints(1, 1, frames.size, 1)),
            full("stsz", ints(0, frames.size), ints(*IntArray(frames.size) { frames[it].size })),
            full("stco", ints(1, offset)),
        )
        val minf = box("minf", full("smhd", ByteArray(4)), box("dinf", full("dref", int(1), full("url ", flags = 1))), stbl)
        val mdia = box(
            "mdia",
            full("mdhd", ints(0, 0, SAMPLE_RATE, samples), short(0x55C4), short(0)),
            full("hdlr", int(0), "soun".ascii(), ByteArray(12), "SoundHandler\u0000".ascii()),
            minf,
        )
        val tkhd = full(
            "tkhd", ints(0, 0, 1, 0, samples), ByteArray(8), short(0), short(0), short(0x0100), short(0), matrix, ints(0, 0),
            flags = 7)
        val mvhd = full(
            "mvhd", ints(0, 0, SAMPLE_RATE, samples, 0x00010000), short(0x0100), ByteArray(10), matrix, ByteArray(24), int(2))
        return box("moov", mvhd, box("trak", tkhd, mdia))
    }

    private fun box(name: String, vararg parts: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(int(8 + parts.sumOf { it.size }))
        out.write(name.ascii())
        parts.forEach(out::write)
        return out.toByteArray()
    }

    private fun full(name: String, vararg parts: ByteArray, flags: Int = 0) = box(name, int(flags), *parts)
    private fun descriptor(tag: Int, body: ByteArray) = byteArrayOf(tag.toByte(), body.size.toByte()) + body
    private fun int(value: Int): ByteArray = ByteBuffer.allocate(4).putInt(value).array()
    private fun ints(vararg values: Int): ByteArray = ByteBuffer.allocate(values.size * 4).apply { values.forEach { putInt(it) } }.array()
    private fun short(value: Int): ByteArray = ByteBuffer.allocate(2).putShort(value.toShort()).array()
    private fun String.ascii() = toByteArray(Charsets.US_ASCII)
}
