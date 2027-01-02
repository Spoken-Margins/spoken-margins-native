package com.spokenmargins.following

import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import com.spokenmargins.contracts.ClubWords
import com.spokenmargins.contracts.ClubsRepository
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.fakes.FakeFollowing
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.lang.reflect.Proxy
import java.time.Instant
import java.time.ZoneId

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w400dp-h880dp-xhdpi")
class FollowingScreenTest {
    @get:Rule val compose = createComposeRule()
    private val services = FakeServices()
    private val navigator = FakeNavigator()
    private val following get() = services.following as FakeFollowing

    private fun tab() = compose.setContent { FollowingScreen(services, navigator) }

    @Test fun theSavedMessageSaysHowManyPrivateFeedsWereLeftOut() {
        assertEquals("Saved what you follow.", savedFollowing(0))
        assertEquals("Saved what you follow. 1 private feed was left out: its link works like a password.", savedFollowing(1))
        assertEquals("Saved what you follow. 2 private feeds were left out: their links work like a password.", savedFollowing(2))
    }

    @Test fun playAddsTheNewestEpisodeAndOpensNowPlaying() {
        following.sources.value = following.sources.value.map { it.copy(playEpisodeId = "episode-1") }
        tab()
        compose.onNodeWithContentDescription("Play the newest from Long Now Radio").performClick()
        compose.waitForIdle()
        assertTrue("add:episode-1" in following.calls)
        assertEquals(listOf("nowPlaying"), navigator.calls)
    }

    @Test fun theHeaderShowsAboveTheRowsAndWhenNothingIsFollowed() {
        compose.setContent { FollowingScreen(services, navigator) { androidx.compose.material3.Text("Your clubs") } }
        compose.onNodeWithText("Your clubs").assertIsDisplayed()
        following.sources.value = emptyList()
        compose.onNodeWithText("You’re not following anything yet").assertExists()
        compose.onNodeWithText("Your clubs").assertIsDisplayed()
    }

    /** Clubs are read after the tab is drawn, so their row arrives late. It has to arrive in sight. */
    @Test fun aHeaderThatArrivesLaterIsInSight() = lateHeader(nothingFollowed = true)

    @Test fun aHeaderThatArrivesLaterIsInSightAboveTheShows() = lateHeader(nothingFollowed = false)

    private fun lateHeader(nothingFollowed: Boolean) {
        var arrived by androidx.compose.runtime.mutableStateOf(false)
        if (nothingFollowed) following.sources.value = emptyList()
        compose.setContent {
            FollowingScreen(services, navigator) { if (arrived) androidx.compose.material3.Text("Your clubs") }
        }
        compose.waitForIdle()
        compose.runOnIdle { arrived = true }
        compose.onNodeWithText("Your clubs").assertIsDisplayed()
    }

    @Test fun aRowOpensTheShow() {
        tab()
        compose.onNodeWithText("Long Now Radio").performClick()
        assertEquals(listOf("source:source-1"), navigator.calls)
    }

    /** A listener holding a club invite has to be told this is where it goes. */
    @Test fun whereClubsAreBuiltTheFollowFormAsksForAnInviteLinkToo() {
        val words = ClubWords(
            "", "", "", "", "", "", "", "", "",
            followPasteLabel = "Paste a link to a show, a list or a club", followFieldPlaceholder = "Paste a feed or invite link",
            "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", emptyList(),
        )
        val clubs = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(ClubsRepository::class.java)) { _, method, _ ->
            check(method.name == "getWords") { method.name }
            words
        } as ClubsRepository
        val withClubs = object : Services by services { override val clubs = clubs }
        compose.setContent { FollowForm(withClubs, FollowingWork.of(following), {}, {}, {}) }
        compose.onNodeWithText("Paste a link to a show, a list or a club").assertIsDisplayed()
        compose.onNodeWithText("Paste a feed or invite link").assertIsDisplayed()
    }

    @Test fun aPastedLinkIsFollowedAndCanBeUndone() {
        tab()
        compose.onNodeWithContentDescription("Follow a show").performClick()
        compose.onNodeWithText("Paste an RSS feed link").performTextInput("https://example.com/new.xml")
        compose.onNodeWithText("Follow").performClick()
        compose.waitForIdle()
        assertTrue("follow:https://example.com/new.xml" in following.calls)
        compose.onNodeWithText("Following Long Now Radio.").assertExists()
        compose.onNodeWithText("Undo").performClick()
        compose.waitForIdle()
        assertTrue(following.sources.value.none { it.feedURL == "https://example.com/new.xml" })
    }

    @Test fun quietShowsStayFoldedAway() {
        following.sources.value = following.sources.value.map { it.copy(quiet = true) }
        tab()
        compose.onNodeWithText("Every show here is Quiet.").assertExists()
        compose.onNode(hasText("The history of salt")).assertDoesNotExist()
        compose.onNodeWithText("Quiet (1)").performClick()
        compose.onNode(hasText("The history of salt")).assertExists()
    }

    @Test fun unfollowingFromTheShowGoesBackAndUndoRestoresIt() {
        compose.setContent { SourceScreen(services, navigator, "source-1") }
        compose.onNodeWithText("Unfollow Long Now Radio").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("back"), navigator.calls)
        compose.onNodeWithText("Undo").performClick()
        compose.waitForIdle()
        assertEquals(listOf("source-1"), following.sources.value.map { it.id })
    }

    @Test fun datesNameTheYearOnlyWhenItIsAnotherOne() {
        val now = Instant.parse("2026-12-24T12:00:00Z")
        val zone = ZoneId.of("UTC")
        assertEquals("Dec 20", shortDate("2026-12-20T09:00:00Z", now, zone))
        assertEquals("Dec 20, 2025", shortDate("2025-12-20T09:00:00Z", now, zone))
        assertEquals(null, shortDate("soon", now, zone))
        assertEquals("1 min", minutes(20_000))
        assertEquals("1 hr 2 min", minutes(3_720_000))
        assertEquals(null, minutes(0))
    }
}
