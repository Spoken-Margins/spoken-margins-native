package com.spokenmargins.data.following

import org.robolectric.RuntimeEnvironment
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import kotlinx.coroutines.flow.first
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
@org.robolectric.annotation.Config(sdk = [36])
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
        val exported = File(repository.exportOpml())
        assertEquals(true, exported.readText().contains("<opml"))
    }

    @Test fun theRulesAndHiddenShowsRead() = runTest {
        val rules = repository.hearLessRules()
        assertEquals(0, rules.rules.size + rules.hidden.size + rules.passed.size + rules.quiet.size)
    }
}
