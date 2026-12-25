package com.spokenmargins.data.importing

import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.LinkList
import kotlinx.coroutines.test.runTest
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

/** Artwork, Listening Edition files and link lists, over the real Swift core. */
@RunWith(RobolectricTestRunner::class)
class ExtrasImportTest {
    private val context: Context = RuntimeEnvironment.getApplication()
    private val importer = SwiftImporter(context, pages = { error("no page is read") })

    @Before fun hasHostBuild() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    private fun json(name: String, text: String) = File(context.cacheDir, name).apply { writeText(text) }
        .let { ImportRequest.File(it.path, name, "application/json") }

    private fun edition(overview: String) = json(
        "edition.json",
        """{"schemaVersion":"spoken-margins.listening-edition.v1","title":"Harbour","sourceURL":"https://example.com/h",
        "text":"The first part.\n\nThe second part.","generator":"test","overview":"$overview",
        "scenes":[{"title":"One","description":"d","summary":"s","startBlock":1,"endBlock":2}]}""",
    )

    @Test fun aListeningEditionAddsItsSourceOnceAndKeepsTheFirstMap() = runTest {
        val first = importer.import(edition("About the harbour."))
        assertTrue("got $first", first is ImportResult.Added)
        assertTrue((importer.import(edition("About the harbour.")) as ImportResult.Added).alreadyHere)
        val other = importer.import(edition("A different reading."))
        assertTrue("got $other", other is ImportResult.Failed)
        assertEquals(1, SwiftCore.call<List<LibraryItem>>("library.list").size)
    }

    @Test fun aLinkListIsReadAndOtherJsonIsNot() = runTest {
        val file = json(
            "list.json",
            """{"schemaVersion":"spoken-margins.link-list.v1","title":"Sea","entries":[
            {"url":"https://example.com/a","title":"A"},{"url":"ftp://example.com/b"},{"url":"https://example.com/feed","follow":true}]}""",
        )
        val list = importer.linkList(file.path)!!
        assertEquals("Sea", list.title)
        assertEquals(
            listOf(LinkList.Entry("https://example.com/a", "A"), LinkList.Entry("https://example.com/feed", follow = true)),
            list.entries,
        )
        assertNotNull(list.note)
        assertNull(importer.linkList(json("other.json", """{"a":1}""").path))
        assertNotNull(importer.linkList(json("new.json", """{"schemaVersion":"spoken-margins.link-list.v9"}""").path)!!.problem)
    }

    @Test fun aPagesPictureIsKeptBesideTheLibrary() = runTest {
        SwiftCore.open(context.filesDir, context.cacheDir)
        val outcome = SwiftCore.call<PageCapture, Outcome>(
            "import.page",
            PageCapture(
                "https://example.com/p", "https://example.com/p", "Pictured", text = "Some words to read.",
                imageURL = "https://example.com/p.jpg",
            ),
        )
        val stored = File(context.filesDir, "item-artwork.json").readText()
        assertTrue(stored, outcome.itemId!! in stored && "p.jpg" in stored)
    }
}
