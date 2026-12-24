package com.spokenmargins.sharing

import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import com.github.takahirom.roborazzi.captureRoboImage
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
class SharingScreensTest {
    @get:Rule val compose = createComposeRule()
    private val services = FakeServices()

    private fun show(dark: Boolean = false, scale: Float = 1f, content: @androidx.compose.runtime.Composable () -> Unit) {
        RuntimeEnvironment.setFontScale(scale)
        compose.setContent { SpokenMarginsTheme(dark) { content() } }
        compose.waitForIdle()
    }

    private fun share(dark: Boolean = false, scale: Float = 1f) =
        show(dark, scale) { ShareScreen(services, FakeNavigator(), "item-episode", emptyList()) }

    private fun settings(dark: Boolean = false, scale: Float = 1f) =
        show(dark, scale) { SharingSettingsScreen(services, onBack = {}) }

    private fun shoot(name: String) = compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name.png")

    @Test fun onlyTickedMarginsAreSent() {
        share()
        shoot("share-light")
        compose.onNodeWithText("Send 1 Margin").performClick()
        compose.waitForIdle()
        assertEquals(listOf("margin-1"), services.sharing.lastRequest!!.margins.map { it.id })
    }

    @Test fun nothingTickedSendsNothing() {
        share()
        compose.onNodeWithText("At 12:34 \u00B7 included").performClick()
        compose.onNodeWithText("Send 0 Margins").assertIsNotEnabled()
    }

    @Test fun shareDark() { share(dark = true); shoot("share-dark") }
    @Test fun shareLarge() { share(scale = 2f); shoot("share-large") }
    @Test fun settingsLight() { settings(); shoot("friends-backup-light") }
    @Test fun settingsDark() { settings(dark = true); shoot("friends-backup-dark") }
    @Test fun settingsLarge() { settings(scale = 2f); shoot("friends-backup-large") }
}
