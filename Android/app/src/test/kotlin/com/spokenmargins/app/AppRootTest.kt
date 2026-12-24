package com.spokenmargins.app

import android.graphics.drawable.AdaptiveIconDrawable
import androidx.compose.ui.test.junit4.createComposeRule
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
        for (tab in listOf("Following", "Margins", "Settings", "Library")) {
            compose.onNodeWithText(tab, useUnmergedTree = true).performClick()
            compose.waitForIdle()
        }
    }

    @Test fun theAppHasItsOwnIcon() {
        val app = RuntimeEnvironment.getApplication()
        assertEquals("ic_launcher", app.resources.getResourceEntryName(app.applicationInfo.icon))
        assertTrue(app.getDrawable(app.applicationInfo.icon) is AdaptiveIconDrawable)
    }
}
