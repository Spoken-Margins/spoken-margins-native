package com.spokenmargins.data.settings

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.DoublePress
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class SettingsTest {
    @get:Rule val folder = TemporaryFolder()

    private val file by lazy { File(folder.root, "settings.preferences_pb") }

    /** Runs [body] against a store that is closed afterwards, as a process exit would close it. */
    private suspend fun launch(body: suspend (DataStoreSettings) -> Unit) {
        val job = Job()
        val store = PreferenceDataStoreFactory.create(scope = CoroutineScope(Dispatchers.IO + job)) { file }
        try {
            body(DataStoreSettings(store, folder.root.resolve("files"), folder.root.resolve("cache"), folder.root.resolve("no_backup"), "0.1 (1)"))
        } finally {
            job.cancelAndJoin()
        }
    }

    @Test fun everySettingSurvivesARestart() = runTest {
        val changed = AppSettings(
            displayName = "Sam", defaultSpeed = 1.6f, skipBackSeconds = 10, skipForwardSeconds = 60, downloadOnWifiOnly = false,
            transcribeMargins = false, headphoneDoublePressAddsMargin = true, firstRunDone = true, headphoneDoublePressMarksPlace = true,
            endMarginByPhrase = false, skipUnit = "paragraph", mixWithOtherAudio = true, storageLimitGB = 20,
            termsAcceptedVersion = "1.0", termsAcceptedAtMs = 42, guideStep = "margin")
        launch { it.update { changed } }
        launch { assertEquals(changed, it.settings.first()) }
    }

    @Test fun aFreshInstallHasIPhonesDefaults() = runTest {
        launch {
            val now = it.settings.first()
            assertEquals(DoublePress.SkipForward, now.doublePress)
            assertEquals(15, now.skipForwardSeconds)
            assertTrue(now.endMarginByPhrase)
            assertFalse(now.firstRunDone)
            assertNull(now.termsAcceptedVersion)
        }
    }

    @Test fun aClearedNameIsNoName() = runTest {
        launch {
            it.update { s -> s.copy(displayName = "Sam") }
            it.update { s -> s.copy(displayName = "  ") }
            assertNull(it.settings.first().displayName)
        }
    }

    private fun write(path: String, bytes: Int) =
        folder.root.resolve(path).apply { parentFile!!.mkdirs(); writeBytes(ByteArray(bytes)) }

    /** The folder names are the ones the Swift handlers, the recorder, the voices and the importer write to. */
    @Test fun storageSortsTheRealFolders() = runTest {
        write("files/library.sqlite", 1)
        write("files/SpokenMargins/interjections/a.m4a", 20)
        write("files/SpokenMargins/recording-drafts/b.json", 3)
        write("files/SpokenMargins/PDFClips/item/1.png", 100)
        write("files/SpokenMargins/SharedPackages/x.spokenmargins", 200)
        write("files/SourceDocuments/book.epub", 400)
        write("files/PodcastAudio/episode.mp3", 5_000)
        write("files/voices/james/model.onnx", 60_000)
        write("no_backup/kitten/model.onnx", 100_000)
        write("no_backup/prepared-narration/item/1.wav", 700_000)
        write("no_backup/tessdata/eng.traineddata", 1_000_000)
        write("cache/roots.pem", 9)
        launch {
            val report = it.storage()
            assertEquals(
                mapOf("Library" to 1L, "Margins and recordings" to 23L, "Imported files" to 700L, "Downloaded episodes" to 5_000L,
                    "Downloaded voices" to 160_000L, "Prepared on this phone" to 1_700_000L),
                report.categories.associate { c -> c.title to c.bytes })
            assertEquals(724, report.protectedBytes)
            assertEquals(1_865_000, report.reproducibleBytes)
        }
    }

    @Test fun clearingKeepsEverythingThatCannotBeMadeAgain() = runTest {
        val kept = listOf(write("files/library.sqlite", 100), write("files/SpokenMargins/interjections/a.m4a", 50),
            write("files/SourceDocuments/book.epub", 30), write("files/something-new/x", 7), write("cache/roots.pem", 5))
        val voice = write("files/voices/james.onnx", 1000)
        val temporary = listOf(write("cache/share/out.spokenmargins", 20), write("cache/page.html", 3))
        launch {
            val before = it.storage()
            assertEquals(187, before.protectedBytes)
            assertEquals(1023, before.reproducibleBytes)
            it.clearCache()
            assertEquals(1000, it.storage().reproducibleBytes)
        }
        for (file in kept + voice) assertTrue(file.path, file.exists())
        for (file in temporary) assertFalse(file.path, file.exists())
    }

    private fun hasCore() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    @Test fun rulesAreSessionKits() = runTest {
        hasCore()
        launch {
            val rules = it.rules()
            assertEquals(listOf(10, 15, 30, 45, 60), rules.skipSeconds)
            assertEquals(listOf("whereCited", "chime", "atEnd"), rules.footnoteModes.map { mode -> mode.id })
            val terms = File(System.getProperty("repository.root")!!,
                "Android/feature/settings/src/main/assets/SPOKEN_MARGINS_TERMS_ANDROID.txt").readText()
            assertTrue("Version ${rules.termsVersion}. Effective ${rules.termsDate}." in terms)
            for (unfinished in listOf("DRAFT", "NOT YET APPROVED", "APPROVAL-DATE")) assertFalse(unfinished, unfinished in terms)
            assertEquals(10, rules.friendHelp.size)
        }
    }

    @Test fun theGuideMovesForwardOnlyAndIsKept() = runTest {
        hasCore()
        launch {
            assertNull(it.advanceGuide("soundStarted").step)
            assertEquals("Guided start · 1 of 3", it.advanceGuide("started").eyebrow)
            assertEquals("listen", it.advanceGuide("soundStarted").step)
            assertEquals("listen", it.advanceGuide("started").step)
        }
        launch {
            assertEquals("margin", it.advanceGuide("promptShown").step)
            assertNull(it.advanceGuide("finish").eyebrow)
            assertEquals("done", it.settings.first().guideStep)
        }
    }

    @Test fun diagnosticsCarryNoNameTitleOrAddress() = runTest {
        hasCore()
        SwiftCore.open(folder.newFolder("core-files"), folder.newFolder("core-cache"))
        launch {
            it.update { s -> s.copy(displayName = "Private Person") }
            val path = it.diagnostics(
                mapOf("lastSourceLinkImport" to "item-My-secret-diary-abc", "lastStatus" to "Read My secret diary",
                    "note" to "failed at https://example.com/secret"), "paused")
            val text = File(path).readText()
            val entries = Json.parseToJsonElement(text).jsonObject
            assertEquals("paused", entries.getValue("playbackStatus").jsonPrimitive.content)
            assertEquals("0.1 (1)", entries.getValue("developerBuild").jsonPrimitive.content)
            for (secret in listOf("Private Person", "secret", "diary")) assertFalse("$secret in $text", secret in text)
        }
    }
}
