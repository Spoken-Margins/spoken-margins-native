package com.spokenmargins.data.sharing

import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.ShareChoice
import com.spokenmargins.contracts.ShareRequest
import com.spokenmargins.contracts.SharingException
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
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

/** Real packets through the real Swift core: nothing here is faked but the network and Android's audio reader. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class SwiftSharingTest {
    @get:Rule val folder = TemporaryFolder()

    private val context: Context = RuntimeEnvironment.getApplication()
    private val fixtures = File(System.getProperty("repository.root")!!, "Contracts/fixtures/web-packets")
    private val importer = object : Importer {
        override suspend fun import(request: ImportRequest): ImportResult = ImportResult.Failed("Offline in this test.")
    }
    private var answer: Pair<Int, String> = 404 to ""
    private val sharing = SwiftSharing(context, importer, fetch = { _, _, into -> into.writeText(answer.second); answer.first }, durationOf = { 1_500L }, shrinker = { _, _ -> false })

    @Before fun open() {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        runBlocking { SwiftCore.open(folder.newFolder("files"), folder.newFolder("cache")) }
    }

    private fun fixture(name: String) = File(fixtures, "$name.spokenmargins").path

    private suspend fun items() = SwiftCore.call<List<LibraryItem>>("library.list")

    private fun fields(vararg pairs: Pair<String, String>) = JsonObject(pairs.associate { it.first to JsonPrimitive(it.second) })

    /** The fixture's page is on example.com, so this adds the episode from the file's own reference. */
    @Test fun aFriendsEpisodeArrivesWithTheirVoice() = runBlocking {
        val preview = sharing.preview(fixture("web-voice"))
        assertEquals("podcast", preview.needs)
        assertTrue(preview.marginCount > 0)
        assertTrue(preview.spokenCount > 0)
        assertTrue(preview.margins.any { it.audioPath != null && File(it.audioPath!!).length() > 0 })

        val layer = sharing.accept(preview.path)

        assertEquals(preview.marginCount, layer.marginCount)
        assertEquals(preview.marginCount, layer.unheardCount)
        assertEquals(listOf(layer.id), sharing.layers.first().map { it.id })
        assertEquals(preview.playableURL, items().single().mediaURL)
        val margins = sharing.layerMargins(layer.id)
        // The voices are kept, so a friend can still be heard after the preview's copy is cleared.
        File(context.cacheDir, "sharing-incoming").deleteRecursively()
        assertTrue(margins.filter { it.audioPath != null }.all { File(it.audioPath!!).exists() })
        assertTrue(margins.all { it.placement.isNotBlank() })
    }

    @Test fun openingTheSameFileTwiceKeepsOneCopy() = runBlocking {
        val first = sharing.accept(fixture("web-voice"))
        val again = sharing.preview(fixture("web-voice"))
        assertEquals(first.itemId, again.alreadyInItemId)
        val second = sharing.accept(again.path)
        assertEquals(first.id, second.id)
        assertEquals(1, sharing.layers.first().size)
        assertEquals(1, items().size)
    }

    @Test fun removedMarginsComeBackWhenTheFileIsOpenedAgain() = runBlocking {
        val layer = sharing.accept(fixture("web-voice"))
        sharing.removeLayer(layer.id)
        assertTrue(sharing.layers.first().isEmpty())
        assertNull(sharing.preview(fixture("web-voice")).alreadyInItemId)
        sharing.accept(fixture("web-voice"))
        assertEquals(1, sharing.layers.first().size)
    }

    /** Web files carry no sender id. Hiding one by id is covered in bridge/Tests, with a file that has one. */
    @Test fun aSenderWithNoIdCannotBeHidden() = runBlocking {
        val layer = sharing.accept(fixture("web-voice"))
        assertTrue(!layer.canHide)
        try {
            sharing.hideSender(layer.id)
            fail()
        } catch (error: SharingException) {
            assertEquals("cannot_hide", error.code)
        }
        assertEquals(1, sharing.layers.first().size)
    }

    /** Every packet the web listener makes opens or says what it needs, and nothing crashes. */
    @Test fun everyWebPacketPreviews() = runBlocking {
        for (file in fixtures.listFiles()!!.filter { it.extension == "spokenmargins" }) {
            val preview = sharing.preview(file.path)
            assertTrue(file.name, preview.itemTitle.isNotBlank())
        }
    }

    @Test fun aFileNeedingTheListenersCopySaysSo() = runBlocking {
        assertEquals("ownCopy", sharing.preview(fixture("app-parent")).needs)
        try {
            sharing.accept(fixture("app-parent"))
            fail()
        } catch (error: SharingException) {
            assertEquals("needs_item", error.code)
        }
        assertTrue(items().isEmpty())
    }

    @Test fun aDamagedFileIsRefusedInPlainWords() = runBlocking {
        val bad = folder.newFile("bad.spokenmargins").apply { writeText("not a packet") }
        try {
            sharing.preview(bad.path)
            fail()
        } catch (error: SharingException) {
            assertTrue(error.message!!, error.message!!.startsWith("This file"))
        }
    }

    @Test fun aLinkThatRanOutSaysSo() = runBlocking {
        answer = 410 to ""
        val url = "https://spokenmargins.com/l/0123456789abcdef0123456789abcdef#${"A".repeat(43)}"
        try {
            sharing.openLink(url)
            fail()
        } catch (error: SharingException) {
            assertEquals("expired", error.code)
        }
        answer = 0 to ""
        try {
            sharing.openLink(url)
            fail()
        } catch (error: SharingException) {
            assertEquals("offline", error.code)
        }
        try {
            sharing.openLink(url.substringBefore('#'))
            fail()
        } catch (error: SharingException) {
            assertEquals("cutOff", error.code)
        }
    }

    /** Sending itself is proven in bridge/Tests, where Margins can be made; this checks what Kotlin says with none. */
    @Test fun anItemWithNoMarginsHasNothingToSend() = runBlocking {
        val item = SwiftCore.call<JsonObject, JsonObject>("library.addText", fields("title" to "Tides", "text" to "The sea was the first clock."))
        val itemId = (item.getValue("id") as JsonPrimitive).content
        val info = sharing.shareInfo(itemId)
        assertTrue(info.margins.isEmpty())
        assertTrue(info.canIncludeText)
        try {
            sharing.export(ShareRequest(itemId, emptyList()))
            fail()
        } catch (error: SharingException) {
            assertEquals("nothing_to_share", error.code)
        }
        assertNull(sharing.backup())
    }

    /**
     * Sending records which Margins went (bridge/Tests reads the marks), so the screens must be told to read them
     * again. A send that records nothing tells nobody (audit S05).
     */
    @Test fun sendingMarginsTellsTheScreensTheyChanged() = runBlocking {
        val item = SwiftCore.call<JsonObject, JsonObject>("library.addText", fields("title" to "Tides", "text" to "The sea was the first clock."))
        val itemId = (item.getValue("id") as JsonPrimitive).content
        val place = JsonObject(mapOf("charStart" to JsonPrimitive(0), "charEnd" to JsonPrimitive(7)))
        SwiftCore.call<JsonObject, JsonObject>("margins.addWritten",
            JsonObject(mapOf("itemId" to JsonPrimitive(itemId), "place" to place, "text" to JsonPrimitive("I don't buy this."))))
        val ids = sharing.shareInfo(itemId).margins.map { it.id }
        assertEquals(1, ids.size)
        val before = StoreChanges.version.value
        sharing.export(itemId, ids, "Dana")
        assertTrue("nothing was told the Margins are now shared", StoreChanges.version.value > before)
    }

    @Test fun nothingIsAskedOfAnyoneBeforeTheListenerAgrees() = runBlocking {
        val asking = SwiftSharing(context, importer, senderCheck = SenderCheck(context, object : LinkProof {
            override fun publicKey(): ByteArray = error("The key was made before the listener agreed.")
            override fun sign(data: ByteArray): ByteArray = error("Signed before the listener agreed.")
            override suspend fun integrityToken(requestHash: String): String = error("Asked Google before the listener agreed.")
            override fun phoneMark(): String = error("The phone's mark was read before the listener agreed.")
        }))
        assertTrue(!asking.linkConsent().agreed)
        try {
            asking.createLink(ShareRequest("item", emptyList()))
            fail()
        } catch (error: SharingException) {
            assertEquals("consent", error.code)
        }
        asking.agreeToLinks()
        assertTrue(asking.linkConsent().agreed)
        assertTrue(!sharing.canCreateLinks)
    }

    private suspend fun added(method: String, json: JsonObject) = SwiftCore.call<JsonObject, JsonObject>(method, json)

    private suspend fun article(title: String, text: String = "The sea was the first clock."): String =
        (added("library.addText", fields("title" to title, "text" to text)).getValue("id") as JsonPrimitive).content

    private suspend fun written(itemId: String, text: String) = added("margins.addWritten", JsonObject(mapOf(
        "itemId" to JsonPrimitive(itemId), "text" to JsonPrimitive(text),
        "place" to JsonObject(mapOf("charStart" to JsonPrimitive(0), "charEnd" to JsonPrimitive(7))))))

    private suspend fun mark(itemId: String) = added("margins.mark", JsonObject(mapOf(
        "itemId" to JsonPrimitive(itemId), "place" to JsonObject(mapOf("charStart" to JsonPrimitive(0))))))

    private fun packets(zip: String) = java.util.zip.ZipFile(zip).use { it.size() }

    /** An item holding only an unanswered mark used to fail the whole backup. */
    @Test fun aSilentMarkDoesNotStopTheBackup() = runBlocking {
        val kept = article("Tides")
        written(kept, "Kept.")
        mark(article("Only marked"))
        val zip = sharing.backup()!!
        assertEquals(1, packets(zip))
        assertTrue(!File(backupNote(zip)).exists())
    }

    /** A packet holds 50 Margins at most. */
    @Test fun aBackupOfManyMarginsOnOneItemHoldsThemAll() = runBlocking {
        val item = article("Long")
        repeat(51) { written(item, "Margin $it") }
        val zip = sharing.backup()!!
        assertEquals(2, packets(zip))
        assertTrue(!File(backupNote(zip)).exists())
    }

    /** It used to say the rest "open next", and nothing did. */
    @Test fun restoreSaysWhichItemNeedsTheListenersCopy() = runBlocking {
        val zip = folder.newFile("b.zip")
        java.util.zip.ZipOutputStream(zip.outputStream()).use { out ->
            out.putNextEntry(java.util.zip.ZipEntry("a.spokenmargins"))
            File(fixture("app-parent")).inputStream().use { it.copyTo(out) }
        }
        val title = sharing.preview(fixture("app-parent")).itemTitle
        val summary = sharing.restore(zip.path)
        assertTrue(summary, title in summary && "restore this backup again" in summary && "next" !in summary)
    }

    /** #7010: they used to come back as a friend's, and every item counted as one. */
    @Test fun aRestoredBackupIsTheListenersOwn() = runBlocking {
        val ids = listOf("One", "Two").map { title -> written(article("Restored $title", "$title harbour kept its hours by the sea."), "On $title.")["id"]!!.jsonPrimitive.content }
        val zip = File(sharing.backup()!!).copyTo(folder.newFile("mine.zip"), overwrite = true)
        ids.forEach { SwiftCore.call<JsonObject, JsonObject>("margins.delete", fields("id" to it)) }
        assertEquals("Added 2 Margins on 2 episodes from your backup.", sharing.restore(zip.path))
        val rows = SwiftCore.call<JsonObject, List<JsonObject>>("margins.list", fields()).filter { row ->
            row["text"]?.jsonPrimitive?.content in listOf("On One.", "On Two.")
        }
        assertEquals(2, rows.size)
        assertTrue("a friend's: $rows", rows.none { "senderName" in it || "layerId" in it })
        assertEquals("2 episodes were already in your Library.", sharing.restore(zip.path))
    }
}
