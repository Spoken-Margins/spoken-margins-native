package com.spokenmargins.app

import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** A tapped share link or packet file opens the friend's Margins, and an item shared in opens that item (audit 2027-01-02). */
@RunWith(RobolectricTestRunner::class)
class OpenRequestTest {
    @get:Rule val compose = createComposeRule()

    @Test fun aTappedShareLinkOpensTheFriendsMargins() {
        var opened = 0
        compose.setContent {
            SpokenMarginsTheme {
                AppRoot(
                    FakeServices(),
                    request = OpenRequest(packet = "https://spokenmargins.com/l/abc123#key"),
                    onRequestOpened = { opened++ },
                )
            }
        }
        // The sample services answer every packet with two Margins from Sam.
        compose.waitUntil(10_000) { compose.onAllNodesWithText("From Sam").fetchSemanticsNodes().isNotEmpty() }
        assertEquals(1, opened)
    }
}
