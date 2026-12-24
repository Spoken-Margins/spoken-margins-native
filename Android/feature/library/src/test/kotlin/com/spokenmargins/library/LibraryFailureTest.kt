package com.spokenmargins.library

import android.content.Context
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.test.core.app.ApplicationProvider
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.LibraryListing
import com.spokenmargins.contracts.LibraryQuery
import com.spokenmargins.contracts.LibraryRepository
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.contracts.fakes.Samples
import com.spokenmargins.design.SpokenMarginsTheme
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
}
