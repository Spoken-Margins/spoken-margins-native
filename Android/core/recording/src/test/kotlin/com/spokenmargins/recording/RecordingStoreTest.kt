package com.spokenmargins.recording

import com.spokenmargins.contracts.MarginDraft
import com.spokenmargins.contracts.MarginPlace
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class RecordingStoreTest {
    @get:Rule val folder = TemporaryFolder()
    private val tone = M4a.framesFromAdts(File(javaClass.getResource("/tone.aac")!!.toURI()))
    private val draft = MarginDraft("item", MarginPlace(mediaTimeMs = 1))

    /** About [seconds] long. */
    private fun record(store: RecordingStore, seconds: Int): File {
        val take = store.begin(draft)
        while (M4a.durationMs(take.frames) < seconds * 1_000L) tone.forEach(take::add)
        return take.finish(byPhrase = true)!!
    }

    @Test fun aCutFarFromTheEndIsRefused() = runBlocking {
        val store = RecordingStore(folder.root)
        val audio = record(store, 40)
        val before = audio.readBytes()
        // What a recognizer counting from the start of its last segment would report.
        store.trim(audio.path, 1_200)
        assertArrayEquals(before, audio.readBytes())
    }

    @Test fun aCutAtTheEndKeepsWhatWasRecorded() = runBlocking {
        val store = RecordingStore(folder.root)
        val audio = record(store, 8)
        val before = audio.readBytes()
        store.trim(audio.path, M4a.durationMs(audio.let { M4a.read(it).size }) - 2_000)
        assert(audio.length() < before.size)
        assertArrayEquals(before, File(folder.root, "SpokenMargins/untrimmed-recordings/${audio.name}").readBytes())
    }

    @Test fun oneRecordingThatCannotBePutTogetherDoesNotStopTheRest() = runBlocking {
        val store = RecordingStore(folder.root)
        val good = record(store, 1)
        val broken = store.begin(draft)
        File(folder.root, "SpokenMargins/recording-drafts/${broken.id}.aac").apply { delete(); mkdir() }
        val found = RecordingStore(folder.root).unsaved()
        assertEquals(listOf(good.path), found.map { it.path })
    }
}
