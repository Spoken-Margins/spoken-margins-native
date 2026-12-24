package com.spokenmargins.library

import android.content.Context
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.LibraryListing
import com.spokenmargins.contracts.LibraryQuery
import com.spokenmargins.contracts.LibraryRepository
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.PlayerController
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.contracts.fakes.Samples
import com.spokenmargins.design.SpokenMarginsTheme
import kotlinx.coroutines.CompletableDeferred
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** What the Swift core can answer that must not stop the app. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w400dp-h1600dp")
class LibraryFailureTest {
    @get:Rule val compose = createComposeRule()
    private val fakes = FakeServices()

    @Before fun forgetChoices() {
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("library", Context.MODE_PRIVATE).edit().clear().commit()
    }

    private fun services(change: (LibraryRepository) -> LibraryRepository) = object : Services by fakes {
        override val library = change(fakes.library)
    }

    @Test fun aListThatCannotBeReadLeavesTheScreenUp() {
        val services = services { real ->
            object : LibraryRepository by real {
                override suspend fun query(query: LibraryQuery): LibraryListing = throw IllegalStateException("database is locked")
            }
        }
        compose.setContent { SpokenMarginsTheme { LibraryScreen(services, FakeNavigator()) } }
        compose.waitForIdle()
        compose.onNodeWithText("Library").assertExists()
    }

    @Test fun twoChaptersWithOneIdBothShow() {
        val services = services { real ->
            object : LibraryRepository by real {
                override suspend fun chapters(itemId: String) =
                    listOf(Chapter("1", "First tide", startMs = 0), Chapter("1", "Second tide", startMs = 60_000))
            }
        }
        compose.setContent { SpokenMarginsTheme { ItemScreen(services, FakeNavigator(), Samples.episode.id) } }
        compose.waitForIdle()
        compose.onNodeWithText("First tide").assertExists()
        compose.onNodeWithText("Second tide").assertExists()
    }

    /** An item page over a player whose start is held until [gate] is let go. */
    private fun starting(navigator: FakeNavigator, gate: CompletableDeferred<Unit>, starts: MutableList<String>) {
        fakes.player.state.value = PlayerState()
        val services = object : Services by fakes {
            override val player = object : PlayerController by fakes.player {
                override suspend fun play(itemId: String, at: MarginPlace?) {
                    starts += itemId
                    fakes.player.play(itemId, at)
                    gate.await()
                }
            }
        }
        compose.setContent { SpokenMarginsTheme { ItemScreen(services, navigator, Samples.article.id) } }
        compose.waitForIdle()
    }

    @Test fun theListenButtonNeverOffersPauseWhileNowPlayingIsOpening() {
        val navigator = FakeNavigator()
        val gate = CompletableDeferred<Unit>()
        val starts = mutableListOf<String>()
        starting(navigator, gate, starts)
        val button = compose.onNode(hasText("Start listening") or hasText("Continue"))
        button.performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Pause").assertDoesNotExist()
        button.performClick()
        gate.complete(Unit)
        compose.waitForIdle()
        assertEquals(listOf(Samples.article.id), starts)
        assertEquals(listOf("nowPlaying"), navigator.calls)
        assertTrue(fakes.player.state.value.playing)
        compose.onNodeWithText("Pause").assertDoesNotExist()
    }

    @Test fun aStartThatFailsGivesTheButtonBack() {
        val navigator = FakeNavigator()
        val gate = CompletableDeferred<Unit>()
        val starts = mutableListOf<String>()
        starting(navigator, gate, starts)
        gate.completeExceptionally(IllegalStateException("No text to read."))
        compose.onNode(hasText("Start listening") or hasText("Continue")).performClick()
        compose.waitForIdle()
        assertEquals(emptyList<String>(), navigator.calls)
        compose.onNodeWithText("Pause").assertExists()
    }
}
