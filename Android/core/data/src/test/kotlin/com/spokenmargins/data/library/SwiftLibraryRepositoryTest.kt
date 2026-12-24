package com.spokenmargins.data.library

import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.LibraryQuery
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** The repository over the real Swift core and a real database. */
class SwiftLibraryRepositoryTest {
    @get:Rule val folder = TemporaryFolder()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val cancelled = mutableListOf<String>()
    private lateinit var library: SwiftLibraryRepository

    private val noDownloads = object : EpisodeDownloads {
        override suspend fun start(itemId: String, userInitiated: Boolean) {}
        override suspend fun remove(itemId: String) {}
        override fun cancel(itemId: String) { cancelled += itemId }
        override suspend fun resume() { resumes++ }
    }
    private var resumes = 0
    private val forgotten = mutableListOf<List<String>>()

    @Before fun open() {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        val files = folder.newFolder("files")
        runBlocking { SwiftCore.open(files, folder.newFolder("cache")) }
        library = SwiftLibraryRepository(noDownloads, scope) { forgotten += it }
    }

    @After fun stop() = scope.cancel()

    private suspend fun add(title: String, text: String = "The sea was the first clock."): String =
        SwiftCore.call<JsonObject, JsonObject>("library.addText", obj("title" to title, "text" to text))
            .getValue("id").jsonPrimitive.content
        .also { StoreChanges.changed() }

    /** Waits for the list to say what [wanted] says, however many reads that takes. */
    private suspend fun items(wanted: (List<LibraryItem>) -> Boolean) = withTimeout(20_000) { library.items.first(wanted) }

    @Test fun whatAnotherPieceWritesShowsUpByItself() = runBlocking {
        assertEquals(emptyList<LibraryItem>(), items { true })
        val watching = async(Dispatchers.Default) { items { list -> list.any { it.title == "Tides" } } }
        // What importing and following do after they write.
        add("Tides")
        assertEquals("Ready to listen", watching.await().single().statusLabel)
    }

    @Test fun whoeverKeepsFilesForAnItemHearsItIsGoneForGood() = runBlocking {
        val one = add("One")
        val two = add("Two")
        library.moveToTrash(listOf(one, two))
        library.deleteForever(listOf(one))
        library.emptyTrash()
        assertEquals(listOf(listOf(one), listOf(two)), forgotten)
    }

    @Test fun undoingATrashPicksTheDownloadUpAgain() = runBlocking {
        val id = add("Tides")
        library.moveToTrash(listOf(id))
        library.restore(listOf(id))
        assertEquals(1, resumes)
    }

    @Test fun trashRestoreAndDeleteForever() = runBlocking {
        val id = add("Tides")
        library.moveToTrash(listOf(id))
        assertEquals(listOf(id), library.trash.first { it.isNotEmpty() }.map { it.id })
        items { it.isEmpty() }
        assertNull(library.item(id).first())
        library.restore(listOf(id))
        items { it.size == 1 }
        library.moveToTrash(listOf(id))
        library.emptyTrash()
        library.trash.first { it.isEmpty() }
        assertNull(library.text(id))
        Unit
    }.also { assertTrue(cancelled.isNotEmpty()) }

    @Test fun finishedItemsLeaveTheEverydayViewAndAreCounted() = runBlocking {
        val heard = add("Heard")
        add("Unheard")
        library.setFinished(heard, true)
        val everyday = library.query(LibraryQuery())
        assertEquals(listOf("Unheard"), everyday.items.map { it.title })
        assertEquals(1, everyday.finishedHidden)
        assertEquals("Unfinished", everyday.filterTitle)
        assertTrue(library.item(heard).first()!!.canMarkUnfinished)
        library.setFinished(heard, false)
        assertEquals(2, library.query(LibraryQuery()).items.size)
    }

    @Test fun searchIgnoresCaseAndAccents() = runBlocking {
        add("Café tides")
        add("Rope")
        assertEquals(listOf("Café tides"), library.search("CAFE").map { it.title })
    }

    @Test fun collectionsKeepTheirOrderAndName() = runBlocking {
        val first = add("One")
        val second = add("Two")
        val made = library.saveCollection(null, "  Sea things ", listOf(second, first, second))
        assertEquals("Sea things", made.name)
        assertEquals(listOf(second, first), made.itemIds)
        library.saveCollection(made.id, "Harbour", listOf(first))
        assertEquals(listOf("Harbour"), library.collections.first { it.singleOrNull()?.name == "Harbour" }.map { it.name })
        library.saveCollection(made.id, "Harbour", listOf(first, second))
        library.setAssignment(made.id, second)
        val set = library.collections.first { it.singleOrNull()?.assignmentItemId == second }.single()
        assertEquals(listOf(second, first), set.itemIds)
        library.saveCollection(made.id, "Harbour", listOf(first))
        library.collections.first { it.singleOrNull()?.let { c -> c.itemIds == listOf(first) && c.assignmentItemId == null } == true }
        library.deleteCollection(made.id)
        library.collections.first { it.isEmpty() }
        assertEquals(2, items { it.size == 2 }.size)
    }

    @Test fun aSavedPlaceReadsBack() = runBlocking {
        val places = SwiftListeningPlaces()
        val id = add("Tides", "🌊 The sea was the first clock. Harbours kept their hours by it.")
        assertEquals(0, places.place(id).charStart)
        val saved = places.save(id, charStart = 20, speed = 1.5f)
        val place = places.place(id)
        assertEquals(20, place.charStart)
        assertEquals(1.5f, place.speed)
        assertEquals(saved.sessionId, place.sessionId)
        assertTrue(places.sessions(id).single().percent > 0)
        assertEquals(20, places.sessions(id).single().charStart)
        assertTrue(library.item(id).first()!!.progress!! > 0f)
        assertEquals(id, library.text(id)!!.itemId)
    }
}
