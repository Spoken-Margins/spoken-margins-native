package com.spokenmargins.data.clubs

import android.app.Activity
import android.content.Context
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.io.File

/** Runs the real Swift core. No test here reaches the live server: the host build refuses to. */
@RunWith(RobolectricTestRunner::class)
class SwiftClubsTest {
    @get:Rule val folder = TemporaryFolder()
    private val context: Context get() = RuntimeEnvironment.getApplication()
    private lateinit var filesDir: File
    /** Settings' sharing name. */
    private val name = MutableStateFlow<String?>("Ana from Settings")
    private var stops = 0

    @Before fun hasHostBuild() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    private suspend fun open(): SwiftClubs {
        filesDir = folder.newFolder("files")
        SwiftCore.open(filesDir, folder.newFolder("cache"))
        return SwiftClubs(context, appBuild = 1, displayName = name, saveDisplayName = { name.value = it },
            leftFront = { stops++ }, duration = { 2_000 })
    }

    @Test fun theSheetWordsAndAFreshPhoneDecode() = runTest {
        val clubs = open()
        assertTrue(clubs.words.consent.isNotEmpty())
        assertEquals(6, clubs.words.reportCategories.size)
        clubs.refresh()
        assertEquals(emptyList<Any>(), clubs.overview.value!!.clubs)
        assertFalse(clubs.overview.value!!.consented)
        assertEquals("none", clubs.readLink("https://example.com/article").kind)
        assertFalse(clubs.screen("0".repeat(32)).present)
        assertNull(clubs.progress("0".repeat(32)))
    }

    @Test fun theNameIsTheOneInSettings() = runTest {
        val clubs = open()
        assertEquals("Ana from Settings", clubs.yourName)
        clubs.yourName = "  Ana  "
        assertEquals("Ana", name.value)
        clubs.yourName = ""
        assertNull(name.value)
    }

    /** The screen that asked may be gone before the core answers; what it changed still has to show. */
    @Test fun aWriteIsAnnouncedEvenWhenItsCallerIsCancelled() = runTest {
        val clubs = open()
        val writes: List<suspend () -> Unit> = listOf(
            { clubs.hideMargin("layer", "margin") }, { clubs.hideSender("layer") }, { clubs.leave("0".repeat(32)) })
        for (write in writes) {
            val before = StoreChanges.version.value
            val job = launch(start = CoroutineStart.UNDISPATCHED) { write() }
            job.cancel()
            job.join()
            assertTrue(StoreChanges.version.value > before)
        }
    }

    @Test fun leavingTheAppStopsTheCheckButTurningThePhoneDoesNot() = runTest {
        open()
        val activity = Robolectric.buildActivity(Activity::class.java).setup()
        activity.recreate()
        assertEquals(0, stops)
        activity.pause().stop()
        assertEquals(1, stops)
        // The real call the default makes.
        SwiftCore.call<JsonObject>("clubs.stopChecks")
    }

    /** Set SM_CLUB_SERVER to a local smserver with clubs switched on. Every reply the screens draw is decoded here. */
    @Test fun aClubIsStartedReadAndLeft() = runTest {
        val server = System.getenv("SM_CLUB_SERVER")
        assumeTrue("SM_CLUB_SERVER is not set", server != null)
        val clubs = open()
        SwiftCore.call<JsonObject, JsonObject>("clubs.useTestServer", JsonObject(mapOf("text" to JsonPrimitive(server))))
        try {
            val club = clubs.start("Thursday Readers", "Ana")
            assertEquals("invite", clubs.readLink(club.link).kind)
            assertTrue(clubs.readLink(club.link).joined)
            clubs.check(club.clubId, pull = true)
            val screen = clubs.screen(club.clubId)
            assertTrue(screen.empty)
            assertEquals("Thursday Readers", screen.name)
            assertEquals(club.link, screen.link)
            assertEquals("invite", screen.pinned.kind)
            assertEquals("Thursday Readers", clubs.postSheet(club.clubId).clubName)
            assertEquals(listOf("Thursday Readers"), clubs.overview.value!!.clubs.map { it.name })
            assertEquals("Ana", name.value)
            clubs.leave(club.clubId)
            assertFalse(clubs.screen(club.clubId).present)
        } finally {
            SwiftCore.call<JsonObject, JsonObject>("clubs.useTestServer", JsonObject(mapOf("text" to JsonPrimitive(""))))
        }
    }
}
