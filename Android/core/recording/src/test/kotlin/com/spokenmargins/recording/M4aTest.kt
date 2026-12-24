package com.spokenmargins.recording

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class M4aTest {
    @get:Rule val folder = TemporaryFolder()

    /** One second of a 440 Hz tone from ffmpeg's AAC encoder: AAC-LC, 48 kHz, mono, as ADTS. */
    private val tone = File(javaClass.getResource("/tone.aac")!!.toURI())
    private val frames = M4a.framesFromAdts(tone)

    @Test fun ourAdtsHeaderIsTheOneFfmpegWrites() {
        val rebuilt = frames.fold(ByteArray(0)) { all, frame -> all + M4a.adts(frame) }
        assertEquals(tone.readBytes().size, rebuilt.size)
        assertEquals(frames.map { it.toList() }, M4a.framesFromAdts(folder.newFile().apply { writeBytes(rebuilt) }).map { it.toList() })
    }

    @Test fun aRecordingCutOffMidFrameKeepsTheWholeFrames() {
        val cut = folder.newFile().apply { writeBytes(tone.readBytes().dropLast(5).toByteArray()) }
        assertEquals(frames.size - 1, M4a.framesFromAdts(cut).size)
    }

    @Test fun theM4aHoldsEveryFrameAndItsLength() {
        val file = File(folder.root, "a.m4a")
        M4a.write(frames, file)
        M4a.read(file).zip(frames).forEach { (read, written) -> assertArrayEquals(written, read) }
        assertEquals(frames.size, M4a.read(file).size)
        assertEquals(M4a.durationMs(frames.size), M4a.durationMs(file))
    }

    @Test fun trimmingKeepsTheStart() {
        val file = File(folder.root, "a.m4a")
        M4a.write(frames, file)
        M4a.trim(file, 500)
        assertEquals(500.0, M4a.durationMs(file)!!.toDouble(), 12.0)
    }

    /** A decoder that isn't ours plays it: the tone comes back, at the right pitch and length. */
    @Test fun ffmpegDecodesWhatWeWrite() {
        assumeTrue("ffmpeg isn't installed", runCatching { ProcessBuilder("ffmpeg", "-version").start().waitFor() == 0 }.getOrDefault(false))
        val file = File(folder.root, "a.m4a")
        M4a.write(frames, file)
        val pcm = File(folder.root, "a.pcm")
        val ffmpeg = ProcessBuilder("ffmpeg", "-v", "error", "-xerror", "-i", file.path, "-f", "s16le", "-y", pcm.path)
            .redirectErrorStream(true).start()
        val complaints = ffmpeg.inputStream.bufferedReader().readText()
        assertEquals("", complaints)
        assertEquals(0, ffmpeg.waitFor())
        val bytes = pcm.readBytes()
        val samples = ShortArray(bytes.size / 2) { ((bytes[it * 2].toInt() and 0xFF) or (bytes[it * 2 + 1].toInt() shl 8)).toShort() }
        assertEquals(48_000.0, samples.size.toDouble(), 2_100.0)
        val middle = samples.copyOfRange(10_000, 34_000)
        val crossings = middle.toList().zipWithNext().count { (a, b) -> a < 0 && b >= 0 }
        assertEquals(440.0 / 2, crossings.toDouble(), 3.0)
    }
}
