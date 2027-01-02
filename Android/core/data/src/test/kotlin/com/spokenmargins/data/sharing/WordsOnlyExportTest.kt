package com.spokenmargins.data.sharing

import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import com.spokenmargins.contracts.ShareChoice
import com.spokenmargins.contracts.ShareRequest
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File

/** A spoken Margin sent as words only leaves its recording on the phone (audit 2027-01-02). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class WordsOnlyExportTest {
    @get:Rule val folder = TemporaryFolder()

    private val context: Context = RuntimeEnvironment.getApplication()
    private val voice = File(System.getProperty("repository.root")!!, "Contracts/fixtures/web-packets/audio/voice-apple.m4a")
    private val importer = object : Importer {
        override suspend fun import(request: ImportRequest): ImportResult = ImportResult.Failed("Offline in this test.")
    }
    private val sharing = SwiftSharing(context, importer, fetch = { _, _, _ -> 404 }, durationOf = { 1_500L }, shrinker = { _, _ -> false })
    private lateinit var files: File

    @Before fun open() {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        files = folder.newFolder("files")
        runBlocking { SwiftCore.open(files, folder.newFolder("cache")) }
    }

    private suspend fun spokenMargin(): String {
        val item = SwiftCore.call<JsonObject, JsonObject>("library.addText", JsonObject(mapOf(
            "title" to JsonPrimitive("Tides"), "text" to JsonPrimitive("The sea was the first clock."))))
        val itemId = (item.getValue("id") as JsonPrimitive).content
        val recording = voice.copyTo(File(files, "SpokenMargins/recordings/said.m4a"))
        SwiftCore.call<JsonObject, JsonObject>("margins.addSpoken", JsonObject(mapOf(
            "itemId" to JsonPrimitive(itemId), "audioPath" to JsonPrimitive(recording.path),
            "place" to JsonObject(mapOf("charStart" to JsonPrimitive(0), "charEnd" to JsonPrimitive(7))))))
        return itemId
    }

    @Test fun wordsOnlySendsNoRecording() = runBlocking {
        val itemId = spokenMargin()
        val margin = sharing.shareInfo(itemId).margins.single()
        val file = sharing.export(ShareRequest(itemId, listOf(ShareChoice(margin.id, text = "The tide sets the hour.", sendVoice = false))))
        assertEquals(0, sharing.preview(file.path).spokenCount)
    }

    /** The other half, so the test above can't pass because nothing spoken is ever sent. */
    @Test fun withItsVoiceTheRecordingGoes() = runBlocking {
        val itemId = spokenMargin()
        val margin = sharing.shareInfo(itemId).margins.single()
        val file = sharing.export(ShareRequest(itemId, listOf(ShareChoice(margin.id, text = "The tide sets the hour.", sendVoice = true))))
        assertEquals(1, sharing.preview(file.path).spokenCount)
    }
}
