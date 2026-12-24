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
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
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
import java.io.File

/** Real packets through the real Swift core: nothing here is faked but the network and Android's audio reader. */
@RunWith(RobolectricTestRunner::class)
class SwiftSharingTest {
    @get:Rule val folder = TemporaryFolder()

    private val context: Context = RuntimeEnvironment.getApplication()
    private val fixtures = File(System.getProperty("repository.root")!!, "Contracts/fixtures/web-packets")
    private val importer = object : Importer {
        override suspend fun import(request: ImportRequest): ImportResult = ImportResult.Failed("Offline in this test.")
    }
    private var answer: Pair<Int, String> = 404 to ""
    private val sharing = SwiftSharing(context, importer, fetch = { _, _, into -> into.writeText(answer.second); answer.first }, durationOf = { 1_500L })

    @Before fun open() {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        runBlocking { SwiftCore.open(folder.newFolder("files"), folder.newFolder("cache")) }
    }

    private fun fixture(name: String) = File(fixtures, "$name.spokenmargins").path

    private suspend fun items() = SwiftCore.call<List<LibraryItem>>("library.list")

    private fun fields(vararg pairs: Pair<String, String>) = JsonObject(pairs.associate { it.first to JsonPrimitive(it.second) })

    @Test fun aFileWithItsTextArrivesAsAnItemWithAFriendsVoice() = runBlocking {
        val preview = sharing.preview(fixture("web-voice"))
        assertTrue(preview.marginCount > 0)
        assertTrue(preview.spokenCount > 0)
        assertTrue(preview.margins.any { it.audioPath != null && File(it.audioPath!!).length() > 0 })

        val layer = sharing.accept(preview.path, if (preview.needs == "ownCopy") addOwnCopy(preview.itemTitle) else null)

        assertEquals(preview.marginCount, layer.marginCount)
        assertEquals(preview.marginCount, layer.unheardCount)
        assertEquals(listOf(layer.id), sharing.layers.first().map { it.id })
        val margins = sharing.layerMargins(layer.id)
        // The voices are kept, so a friend can still be heard after the preview's cache is cleared.
        File(context.cacheDir, "sharing-incoming").deleteRecursively()
        assertTrue(margins.filter { it.audioPath != null }.all { File(it.audioPath!!).exists() })
        assertTrue(margins.all { it.placement.isNotBlank() })
    }

    private suspend fun addOwnCopy(title: String): String? {
        fail("the voice fixture should carry its text, not need a copy of $title")
        return null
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

    @Test fun aHiddenSenderIsGoneAndCanBeShownAgain() = runBlocking {
        val layer = sharing.accept(fixture("web-voice"))
        if (!layer.canHide) return@runBlocking
        sharing.hideSender(layer.id)
        assertTrue(sharing.layers.first().isEmpty())
        sharing.unhideSender(sharing.hiddenSenders.first().single().senderId)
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
        val needsCopy = fixtures.listFiles()!!.filter { it.extension == "spokenmargins" }
            .firstOrNull { sharing.preview(it.path).needs == "ownCopy" } ?: return@runBlocking
        try {
            sharing.accept(needsCopy.path)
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
}
