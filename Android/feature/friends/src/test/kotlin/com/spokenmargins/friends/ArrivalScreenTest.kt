package com.spokenmargins.friends

import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.FriendLayer
import com.spokenmargins.contracts.FriendMargin
import com.spokenmargins.contracts.PacketPreview
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SharingException
import com.spokenmargins.contracts.SharingRepository
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], qualifiers = "w400dp-h860dp-xhdpi")
class ArrivalScreenTest {
    @get:Rule val compose = createComposeRule()
    private val fakes = FakeServices()
    private val navigator = FakeNavigator()

    private fun services(sharing: SharingRepository): Services = object : Services by fakes {
        override val sharing = sharing
    }

    private val needsCopy = object : SharingRepository by fakes.sharing {
        override suspend fun preview(path: String) = PacketPreview(
            path, "Sam", "The history of salt", "Long Now Radio", 2, 1, needs = "ownCopy")
    }

    private val map = object : SharingRepository by fakes.sharing {
        override suspend fun preview(path: String) = PacketPreview(
            path, "Sam", "The history of salt", marginCount = 0, needs = "map", matchingItemId = "article-1", chapterCount = 3)
    }

    @Test fun aSharedMapWaitsForATapThenSaysWhatWasAdded() {
        show(services(map))
        compose.onNodeWithText("3 chapters", substring = true).assertExists()
        shoot("map-offer-light")
        compose.onNodeWithText("Add the Listening Map").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Added the Listening Map", substring = true).assertExists()
        shoot("map-added-light")
        compose.onNodeWithText("Open the item").performClick()
        assertEquals(listOf("item:item-article"), navigator.calls)
    }

    @Test fun mapOfferDark() { show(services(map), dark = true); shoot("map-offer-dark") }
    @Test fun mapOfferLarge() { show(services(map), scale = 2f); shoot("map-offer-large") }

    private val stuck = object : SharingRepository by fakes.sharing {
        override suspend fun removeLayer(id: String) = throw SharingException("x", "The Library is busy.")
    }

    @Test fun aRemoveThatFailsSaysSoInsteadOfClosing() {
        show(services(stuck))
        compose.onNodeWithContentDescription("More about these Margins").performClick()
        compose.onNodeWithText("Remove these Margins").performClick()
        compose.onNodeWithText("Remove").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("The Library is busy.").assertExists()
        assertEquals(emptyList<String>(), navigator.calls)
    }

    private val failing = object : SharingRepository by fakes.sharing {
        override suspend fun preview(path: String): PacketPreview =
            throw SharingException("expired", "This link has expired. Ask your friend to share it again.")
    }

    @Test fun theCopyTheListenerPicksIsTheOneTheMarginsGoTo() {
        val accepted = mutableListOf<String?>()
        val sharing = object : SharingRepository by needsCopy {
            override suspend fun accept(path: String, itemId: String?): FriendLayer {
                accepted += itemId
                return fakes.sharing.accept(path, itemId)
            }
        }
        show(services(sharing))
        compose.onNodeWithText("Tides and timekeeping").performScrollTo().performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Listen with Sam", substring = true).fetchSemanticsNodes().isNotEmpty() }
        assertEquals(listOf<String?>("item-article"), accepted)
    }

    @Test fun aWrongCopyAsksForTheRightOne() {
        val wrong = object : SharingRepository by fakes.sharing {
            override suspend fun accept(path: String, itemId: String?): FriendLayer =
                throw SharingException("fileDoesNotMatchLibrary", "That copy is a different article.")
        }
        show(services(wrong))
        compose.onNodeWithText("That copy is a different article.").assertExists()
        compose.onNodeWithText("Or choose your copy").assertExists()
    }

    private fun show(services: Services, dark: Boolean = false, scale: Float = 1f) {
        RuntimeEnvironment.setFontScale(scale)
        compose.setContent { SpokenMarginsTheme(dark) { ArrivalScreen(services, navigator, "/x.spokenmargins") } }
        compose.waitForIdle()
    }

    private fun shoot(name: String) = compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name.png")

    @Test fun aFriendsFileGoesStraightInAndPlays() {
        show(fakes)
        compose.onNodeWithText("From Sam").assertExists()
        shoot("arrived-light")
        compose.onNodeWithText("Listen with Sam", substring = true).performClick()
        compose.waitForIdle()
        assertEquals(listOf("nowPlaying"), navigator.calls)
    }

    @Test fun arrivedDark() { show(fakes, dark = true); shoot("arrived-dark") }
    @Test fun arrivedLarge() { show(fakes, scale = 2f); shoot("arrived-large") }

    @Test fun aFileWithoutItsSourceAsksForTheListenersCopy() {
        show(services(needsCopy))
        compose.onNodeWithText("Add it to your Library").assertExists()
        shoot("needs-copy-light")
        compose.onNodeWithText("Add it to your Library").performClick()
        assertEquals(listOf("add"), navigator.calls)
    }

    @Test fun needsCopyDark() { show(services(needsCopy), dark = true); shoot("needs-copy-dark") }
    @Test fun needsCopyLarge() { show(services(needsCopy), scale = 2f); shoot("needs-copy-large") }

    @Test fun aLinkThatRanOutSaysSoAndCloses() {
        show(services(failing))
        compose.onNodeWithText("This link has expired.", substring = true).assertExists()
        shoot("failed-light")
        compose.onNodeWithText("Close").performScrollTo().performClick()
        assertEquals(listOf("back"), navigator.calls)
    }

    @Test fun failedDark() { show(services(failing), dark = true); shoot("failed-dark") }
    @Test fun failedLarge() { show(services(failing), scale = 2f); shoot("failed-large") }
}
