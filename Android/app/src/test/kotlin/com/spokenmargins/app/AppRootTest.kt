package com.spokenmargins.app

import android.graphics.drawable.AdaptiveIconDrawable
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

@RunWith(RobolectricTestRunner::class)
class AppRootTest {
    @get:Rule val compose = createComposeRule()

    @Test fun everyTabOpens() {
        compose.setContent { SpokenMarginsTheme { AppRoot(FakeServices()) } }
        // Each with words only that tab's screen draws.
        val screens = listOf("Following" to "2 new", "Margins" to "Search your notes or a title",
            "Settings" to "Friends & Sharing", "Library" to "Search title, source, author, or friend")
        for ((tab, drawn) in screens) {
            compose.onNodeWithText(tab, useUnmergedTree = true).performClick()
            compose.waitForIdle()
            compose.onNodeWithText(drawn, useUnmergedTree = true).assertExists()
        }
    }

    /** What the share sheet's "Open Spoken Margins" sends: the item's own screen, which has no tabs. */
    @Test fun openingWhatWasSharedInShowsThatItem() {
        var opened = 0
        compose.setContent {
            SpokenMarginsTheme {
                AppRoot(FakeServices(), request = OpenRequest(itemId = "item-article"), onRequestOpened = { opened++ })
            }
        }
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Settings", useUnmergedTree = true).fetchSemanticsNodes().isEmpty() }
        compose.onAllNodesWithText("Tides and timekeeping", useUnmergedTree = true).onFirst().assertExists()
        assertEquals(1, opened)
    }

    @Test fun theAppHasItsOwnIcon() {
        val app = RuntimeEnvironment.getApplication()
        assertEquals("ic_launcher", app.resources.getResourceEntryName(app.applicationInfo.icon))
        assertTrue(app.getDrawable(app.applicationInfo.icon) is AdaptiveIconDrawable)
    }
}
