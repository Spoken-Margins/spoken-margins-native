package com.spokenmargins.data.importing

import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Files written by ffmpeg, three chapters over three seconds. */
class AudioChaptersTest {
    @get:Rule val folder = TemporaryFolder()

    private val expected = listOf(
        AudioChapter("Opening", 0, 1_000), AudioChapter("Müller's tide — №2", 1_000, 2_500), AudioChapter("Close", 2_500, 3_000),
    )

    private fun fixture(name: String) = javaClass.getResourceAsStream("/importing/$name")!!.use { it.readBytes() }
    private fun read(bytes: ByteArray) = AudioChapters.read(folder.newFile().apply { writeBytes(bytes) }, 3_000)

    /** Hides a box by renaming it, so the other way of finding chapters is the only one left. */
    private fun without(bytes: ByteArray, type: String): ByteArray {
        val text = String(bytes, Charsets.ISO_8859_1)
        assert(type in text)
        return text.replace(type, "skip").toByteArray(Charsets.ISO_8859_1)
    }

    @Test fun anMp4sChapterTrackIsRead() {
        for (name in listOf("chapters.m4a", "chapters-front.m4a")) assertEquals(name, expected, read(without(fixture(name), "chpl")))
    }

    @Test fun anMp4sChapterListIsReadWhenThereIsNoTrack() {
        assertEquals(expected, read(without(fixture("chapters.m4a"), "chap")))
    }

    @Test fun anMp3sChaptersAreReadInBothTagVersions() {
        for (name in listOf("chapters.mp3", "chapters-v23.mp3")) assertEquals(name, expected, read(fixture(name)))
    }

    @Test fun aDamagedOrPlainFileHasNoChaptersAndDoesNotThrow() {
        val m4a = fixture("chapters.m4a")
        assertEquals(emptyList<AudioChapter>(), read(ByteArray(64)))
        assertEquals(emptyList<AudioChapter>(), read("short".toByteArray()))
        for (cut in listOf(20, 200, 900, m4a.size - 30)) read(m4a.copyOf(cut))
        val mp3 = fixture("chapters.mp3")
        for (cut in listOf(12, 60, 200)) read(mp3.copyOf(cut))
        for (at in 0 until m4a.size step 7) read(m4a.copyOf().also { it[at] = 0x7f })
    }
}
