package com.spokenmargins.app

import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class AppRootTest {
    @get:Rule val compose = createComposeRule()

    @Test fun everyTabOpens() {
        compose.setContent { SpokenMarginsTheme { AppRoot(FakeServices()) } }
        for (tab in listOf("Following", "Margins", "Settings", "Library")) {
            compose.onNodeWithText(tab, useUnmergedTree = true).performClick()
            compose.waitForIdle()
        }
    }
}
