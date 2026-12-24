package com.spokenmargins.data.importing

import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.io.File

/** What the web view hands to Swift, and the rules Swift gives the web view. Loading a page itself needs a phone. */
@RunWith(RobolectricTestRunner::class)
class PageImportTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    @Before fun open() {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        kotlinx.coroutines.runBlocking { SwiftCore.open(context.filesDir, context.cacheDir) }
    }

    private suspend fun setup(url: String) = SwiftCore.call<PageAddress, PageSetup>("import.pageSetup", PageAddress(url))
    private suspend fun refused(vararg urls: String) = SwiftCore.call<Navigation, Refused>(
        "import.navigation", Navigation("https://example.com/a", urls.toList()),
    ).message

    @Test fun aCapturedArticleIsStoredWithItsTitleAndAuthor() = runTest {
        val capture = PageReader.capture(
            "https://example.com/tides",
            Json.parseToJsonElement(
                """{"source":{"url":"https://example.com/tides","title":"On Tides","author":"R. Carson"},"text":"## On Tides\n\nThe sea rises twice a day."}""",
            ),
        )!!
        val outcome = SwiftCore.call<PageCapture, Outcome>("import.page", capture)
        assertEquals("added", outcome.status)
        val item = SwiftCore.call<JsonObject, JsonObject>("library.item", JsonObject(mapOf("id" to JsonPrimitive(outcome.itemId))))
        assertTrue(item.toString(), "\"On Tides\"" in item.toString() && "twice a day" in item.toString())
    }

    @Test fun eachKindOfPageGetsIPhonesRules() = runTest {
        assertEquals("article", setup("https://example.com/essay").kind)
        assertEquals("chatgpt", setup("https://chatgpt.com/share/6700c5c0-1234-8000-9abc-def012345678").kind)
        val claude = setup("https://claude.ai/share/0f0a1b2c-1111-2222-3333-444455556666")
        assertEquals("claude", claude.kind)
        assertNotNull(claude.startScript)
    }

    @Test fun aPageThatLeavesHttpsOrLoopsIsRefused() = runTest {
        assertNull(refused("https://example.com/b"))
        assertNotNull(refused("http://example.com/b"))
        assertNotNull(refused("intent://open"))
        assertNotNull(refused(*Array(8) { "https://example.com/$it" }))
    }
}
