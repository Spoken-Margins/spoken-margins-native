package com.spokenmargins.data.margins

import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginDraft
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.RecordingFiles
import com.spokenmargins.contracts.StoreChanges
import com.spokenmargins.contracts.Transcriber
import com.spokenmargins.contracts.Transcript
import com.spokenmargins.contracts.TranscriptWord
import com.spokenmargins.contracts.UnsavedRecording
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Runs the real Swift core; only the phone's recognizer and the audio files are stand-ins. */
@OptIn(ExperimentalCoroutinesApi::class)
class SwiftMarginsRepositoryTest {
    @get:Rule val folder = TemporaryFolder()
    private lateinit var filesDir: File

    @Before fun hasHostBuild() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    private class Words(var transcript: Transcript?) : Transcriber {
        override suspend fun available() = true
        override suspend fun transcribe(audioPath: String) = transcript
    }

    private class Files(var byPhrase: Boolean = false, var orphans: List<UnsavedRecording> = emptyList()) : RecordingFiles {
        var trimmedAt: Long? = null
        var lengthReadOn: String? = null
        var lengthReads = 0
        var broken = false
        val saved = mutableListOf<String>()
        override fun endedByPhrase(path: String) = byPhrase
        override fun durationMs(path: String): Long {
            lengthReadOn = Thread.currentThread().name
            lengthReads += 1
            return 4_000L
        }
        override suspend fun trim(path: String, atMs: Long) { trimmedAt = atMs }
        override fun saved(path: String) { saved += path }
        override suspend fun unsaved() = if (broken) error("disk full") else orphans
    }

    private val article = "Tides 🌊 and time.\n\nThe sea was the first clock. A pilot read it."

    private suspend fun openWithArticle(): String {
        filesDir = folder.newFolder("files")
        SwiftCore.open(filesDir, folder.newFolder("cache"))
        val added = SwiftCore.call<JsonObject, JsonElement>(
            "library.addText", JsonObject(mapOf("title" to JsonPrimitive("Tides"), "text" to JsonPrimitive(article))))
        return added.jsonObject.getValue("id").jsonPrimitive.content
    }

    private fun recording(name: String = "a") =
        File(filesDir, "SpokenMargins/interjections/$name.m4a").apply { parentFile!!.mkdirs(); writeText("audio") }.path

    private fun TestScope.repository(words: Transcriber, files: RecordingFiles = Files()) =
        SwiftMarginsRepository(words, files, scope = TestScope(UnconfinedTestDispatcher(testScheduler)))

    private suspend fun SwiftMarginsRepository.until(ready: (List<Margin>) -> Boolean) = all.first(ready)

    @Test fun aWrittenMarginKeepsItsUtf16PlaceAfterAnEmoji() = runTest {
        val item = openWithArticle()
        val start = article.indexOf("The sea")
        val repository = repository(Words(null))
        val margin = repository.addWritten(item, MarginPlace(charStart = start), "  Lovely line.  ")
        assertEquals("Lovely line.", margin.text)
        assertEquals(start, margin.place.charStart)
        assertTrue(margin.place.quote!!.startsWith("The sea was the first clock."))
        assertEquals(listOf(margin.id), repository.forItem(item).first().map { it.id })
    }

    @Test fun aMarkedSpotShowsAsAMarkUntilItIsWrittenOn() = runTest {
        val item = openWithArticle()
        val repository = repository(Words(null))
        repository.mark(item, MarginPlace(charStart = article.indexOf("The sea")))
        val mark = repository.all.first().single()
        assertTrue(mark.mark)
        repository.editText(mark.id, "Why the sea?")
        assertEquals(false, repository.all.first().single().mark)
    }

    @Test fun starEditDeleteAndUndo() = runTest {
        val item = openWithArticle()
        val repository = repository(Words(null))
        val id = repository.addWritten(item, MarginPlace(charStart = 0), "First").id
        repository.setStarred(id, true)
        repository.editText(id, "Second")
        val edited = repository.all.first().single()
        assertTrue(edited.starred)
        assertEquals("Second", edited.text)
        repository.delete(id)
        assertEquals(emptyList<Margin>(), repository.all.first())
        repository.undoDelete(id)
        assertEquals("Second", repository.all.first().single().text)
    }

    @Test fun aSpokenMarginGetsItsWords() = runTest {
        val item = openWithArticle()
        val files = Files()
        val repository = repository(Words(Transcript("The harbour kept time.")), files)
        val path = recording()
        repository.addSpoken(item, MarginPlace(charStart = 0), path)
        val margin = repository.until { rows -> rows.any { it.text != null } }.single()
        assertEquals("The harbour kept time.", margin.text)
        assertEquals(File(path).canonicalPath, File(margin.audioPath!!).canonicalPath)
        assertEquals(listOf(path), files.saved)
        assertNull(files.trimmedAt)
    }

    @Test fun stopMarginComesOffTheWordsAndTheRecording() = runTest {
        val item = openWithArticle()
        val spoken = listOf("I" to 0L, "agree" to 400L, "stop" to 2_000L, "margin" to 2_400L)
        val files = Files(byPhrase = true)
        val repository = repository(
            Words(Transcript("I agree. Stop margin.", spoken.map { TranscriptWord(it.first, it.second, it.second + 300) })), files)
        repository.addSpoken(item, MarginPlace(charStart = 0), recording())
        val margin = repository.until { rows -> rows.any { it.text != null } }.single()
        assertEquals("I agree.", margin.text)
        assertEquals(1_850L, files.trimmedAt)
    }

    @Test fun noWordsLeavesTheRecordingAndOffersRetry() = runTest {
        val item = openWithArticle()
        val words = Words(null)
        val repository = repository(words)
        val id = repository.addSpoken(item, MarginPlace(charStart = 0), recording()).id
        assertTrue(repository.until { rows -> rows.any { it.transcriptFailed } }.single().audioPath != null)
        words.transcript = Transcript("Second time.")
        repository.retryTranscription(id)
        assertEquals("Second time.", repository.until { rows -> rows.any { it.text != null } }.single().text)
    }

    @Test fun aRecordingTheAppDiedBeforeSavingIsSavedOnce() = runTest {
        val item = openWithArticle()
        val path = recording()
        val orphan = UnsavedRecording(path, MarginDraft(item, MarginPlace(charStart = 0)))
        assertNotNull(repository(Words(null), Files(orphans = listOf(orphan))).all.first().single().audioPath)
        // The next launch finds the same note again (the app died before it was removed): no second Margin.
        val files = Files(orphans = listOf(orphan))
        assertEquals(1, repository(Words(null), files).all.first().size)
        assertEquals(listOf(path), files.saved)
    }

    @Test fun aRecordingsLengthIsReadOnceAndNotOnTheCallersThread() = runTest {
        val item = openWithArticle()
        val files = Files()
        val repository = repository(Words(null), files)
        repository.addSpoken(item, MarginPlace(charStart = 0), recording())
        repository.until { rows -> rows.any { it.transcriptFailed } }
        repository.refresh()
        assertEquals(1, files.lengthReads)
        files.lengthReadOn = null
        repository(Words(null), files).all.first()
        assertTrue(files.lengthReadOn != Thread.currentThread().name)
    }

    @Test fun aRecoveryThatFailsStillShowsTheMargins() = runTest {
        val item = openWithArticle()
        repository(Words(null)).addWritten(item, MarginPlace(charStart = 0), "Kept")
        val files = Files().apply { broken = true }
        assertEquals("Kept", repository(Words(null), files).all.first().single().text)
    }

    @Test fun aScreenAlreadyOpenSeesWhatSomethingElseWrote() = runTest(UnconfinedTestDispatcher()) {
        val item = openWithArticle()
        val screen = repository(Words(null))
        var rows = emptyList<Margin>()
        backgroundScope.launch { screen.all.collect { rows = it } }
        screen.all.first()
        // Another writer, such as an accepted packet, goes to the same database and only says that it did.
        SwiftCore.call<JsonObject, JsonElement>("margins.addWritten", JsonObject(mapOf(
            "itemId" to JsonPrimitive(item), "place" to JsonObject(mapOf("charStart" to JsonPrimitive(0))),
            "text" to JsonPrimitive("From elsewhere"))))
        StoreChanges.changed()
        screen.all.first { it.isNotEmpty() }
        withContext(Dispatchers.Default) { withTimeout(10_000) { while (rows.isEmpty()) delay(5) } }
        assertEquals(listOf("From elsewhere"), rows.map { it.text })
    }
}
