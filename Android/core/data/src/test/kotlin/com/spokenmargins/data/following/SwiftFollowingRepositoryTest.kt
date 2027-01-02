package com.spokenmargins.data.following

import org.robolectric.RuntimeEnvironment
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import android.content.Intent
import android.content.pm.ApplicationInfo
import com.spokenmargins.contracts.FollowResult
import com.spokenmargins.contracts.StoreChanges
import org.robolectric.Shadows.shadowOf
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

/** The repository against the real Swift core, so a field renamed on either side fails here. */
@RunWith(RobolectricTestRunner::class)
class SwiftFollowingRepositoryTest {
    @get:Rule val folder = TemporaryFolder()
    private val importer = object : Importer {
        override suspend fun import(request: ImportRequest): ImportResult = ImportResult.Failed("no network in tests")
    }
    private val repository = SwiftFollowingRepository(RuntimeEnvironment.getApplication(), importer)

    @Before fun open() = runTest {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        SwiftCore.open(folder.newFolder("files"), folder.newFolder("cache"))
    }

    @Test fun aNewLibraryFollowsNothing() = runTest {
        assertEquals(emptyList<Any>(), repository.sources.first())
        assertEquals(emptyList<Any>(), repository.collections.first())
        assertNull(repository.show("subscription-missing").first())
    }

    @Test fun collectionsAreNamedByTheCoresRules() = runTest {
        assertNull(repository.createCollection("Sea things"))
        assertEquals(listOf("Sea things"), repository.collections.first().map { it.name })
        val refusal = repository.createCollection("sea things")
        assertEquals(1, repository.collections.first().size)
        assertEquals(true, !refusal.isNullOrEmpty())
    }

    @Test fun anotherAppsFileIsReadBeforeAnythingIsFollowed() = runTest {
        val file = folder.newFile("subscriptions.opml")
        file.writeText(
            """<?xml version="1.0"?><opml version="2.0"><head><title>x</title></head><body>
            <outline text="Sea"><outline type="rss" text="Tide Table" xmlUrl="http://example.com/tide.xml"/></outline>
            </body></opml>""")
        val preview = repository.previewOpml(file.path)
        assertEquals(listOf("Tide Table" to "https://example.com/tide.xml"), preview.toFollow.map { it.title to it.url })
        assertEquals(listOf("Sea"), preview.listNames)
        assertEquals(emptyList<Any>(), repository.sources.first())
        val exported = File(repository.exportOpml().path)
        assertEquals(true, exported.readText().contains("<opml"))
    }

    @Test fun aWriteAnywhereInTheLibraryIsReadAgain() = runBlocking<Unit> {
        val seen = java.util.concurrent.CopyOnWriteArrayList<List<String>>()
        val watching = launch(Dispatchers.Default) { repository.collections.collect { lists -> seen += lists.map { it.name } } }
        pollFor { seen.size == 1 }
        SwiftCore.call<JsonObject, JsonObject>("following.lists.create", JsonObject(mapOf("name" to JsonPrimitive("Elsewhere"))))
        StoreChanges.changed()
        pollFor { seen.lastOrNull() == listOf("Elsewhere") }
        watching.cancel()
    }

    private fun pollFor(done: () -> Boolean) {
        val deadline = System.nanoTime() + 20_000_000_000
        while (!done()) {
            check(System.nanoTime() < deadline) { "never happened" }
            Thread.sleep(10)
        }
    }

    @Test fun aRefreshAndAnUnreadableTranscriptSpeakTheCoresShapes() = runTest {
        repository.refresh(force = true)
        val before = StoreChanges.version.value
        val links = JsonArray(listOf(JsonObject(mapOf("url" to JsonPrimitive("file:///nowhere.vtt"), "type" to JsonPrimitive("text/vtt")))))
        // Throws if the core can't read what Kotlin sends back; a file address is never read, so nothing changes.
        val reply = SwiftCore.call<PendingTranscript, JsonObject>("following.transcript.fetch", PendingTranscript("item-nowhere", links))
        assertEquals(JsonPrimitive(false), reply["attached"])
        PublisherTranscripts.fetch(PendingTranscript("item-nowhere", links))
        assertEquals(before, StoreChanges.version.value)
    }

    @Test fun aPastedClubInviteOpensJoinInsteadOfBeingAskedAsAFeed() = runTest {
        val app = RuntimeEnvironment.getApplication()
        app.applicationInfo.flags = app.applicationInfo.flags or ApplicationInfo.FLAG_DEBUGGABLE
        // A made-up club: the id is the key's own, or the link reads as damaged.
        val link = "https://spokenmargins.proximitytoprogress.com/c/bf2465cad01515ce02beff6821f868f1#PUa4qyBTd9qg6p_DJ6g00TMJ4qNRhIf5Se4FUdWMymQ"
        val result = repository.followLink("Join our club: $link")
        assertEquals(FollowResult.Choose(emptyList()), result)
        val opened = shadowOf(app).nextStartedActivity
        assertEquals(Intent.ACTION_VIEW, opened.action)
        assertEquals("/c/", opened.data!!.path!!.take(3))
        assertEquals(app.packageName, opened.`package`)
    }

    @Test fun theRulesAndHiddenShowsRead() = runTest {
        val rules = repository.hearLessRules()
        assertEquals(0, rules.rules.size + rules.hidden.size + rules.passed.size + rules.quiet.size)
    }
}
