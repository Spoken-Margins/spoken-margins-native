package com.spokenmargins.sharing

import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.SentLink
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SharingRepository
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import kotlinx.coroutines.CompletableDeferred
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
    private val fakes = FakeServices()
    private val recording = java.io.File.createTempFile("margin", ".m4a")
    private var recordingPath = recording.path
    private var copies = 1

    /** The fake's Margins, with a recording that is really there. */
    private val services = object : Services by fakes {
        override val sharing = object : SharingRepository by fakes.sharing {
            override suspend fun shareInfo(itemId: String) = fakes.sharing.shareInfo(itemId).let { info ->
                val margins = info.margins.map { it.copy(audioPath = it.audioPath?.let { recordingPath }) }
                info.copy(margins = if (copies == 1) margins else List(copies) { margins.first().copy(id = "copy-$it") })
            }
        }
    }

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

    @Test fun aBuildThatCannotMakeLinksOffersOnlyTheFile() {
        share()
        compose.onNodeWithText("Share as a link").assertDoesNotExist()
    }

    /** Nothing is made until the listener agrees. */
    @Test fun aLinkAsksFirstAndIsMadeOnlyOnYes() {
        fakes.sharing.canCreateLinks = true
        share()
        shoot("share-with-link")
        compose.onNodeWithText("Share as a link").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Not Now").performClick()
        compose.waitForIdle()
        assertEquals(null, fakes.sharing.lastRequest)
        compose.onNodeWithText("Share as a link").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Share as Link").performClick()
        compose.waitForIdle()
        assertEquals(listOf("margin-1"), fakes.sharing.lastRequest!!.margins.map { it.id })
    }

    @Test fun aSentLinkCanBeStopped() {
        fakes.sharing.canCreateLinks = true
        fakes.sharing.sent = listOf(SentLink("link-1", "Today, 4:00 PM", "Opened \u00B7 ends 23 Jan", canStop = true))
        share(scale = 2f)
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("Stop link"))
        shoot("share-sent-link-large")
        compose.onNodeWithText("Stop link").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Keep it").performClick()
        compose.waitForIdle()
        assertEquals(1, fakes.sharing.sent.size)
        compose.onNodeWithText("Stop link").performClick()
        compose.waitForIdle()
        compose.onNode(hasText("Stop link") and hasAnyAncestor(isDialog())).performClick()
        compose.waitForIdle()
        assertEquals(emptyList<SentLink>(), fakes.sharing.sent)
        compose.onNodeWithText("Stop link").assertDoesNotExist()
    }

    /** Sent links arrive after the screen does, so nothing may move when they come (AGENTS.md, #6478). */
    @Test fun sentLinksArrivingLaterMoveNoButton() {
        fakes.sharing.canCreateLinks = true
        val arrival = CompletableDeferred<Unit>()
        val late = object : Services by services {
            override val sharing = object : SharingRepository by services.sharing {
                override suspend fun sentLinks(itemId: String, ask: Boolean): List<SentLink> {
                    arrival.await()
                    return listOf(SentLink("link-1", "Today, 4:00 PM", "ends 23 Jan", canStop = true))
                }
            }
        }
        show { ShareScreen(late, FakeNavigator(), "item-episode", emptyList()) }
        fun places() = listOf("Friends, backup and hidden senders", "Send 1 Margin", "Share as a link")
            .map { compose.onNodeWithText(it).fetchSemanticsNode().boundsInRoot }
        val before = places()
        arrival.complete(Unit)
        compose.waitForIdle()
        assertEquals(before, places())
    }

    @Test fun onlyTickedMarginsAreSent() {
        share()
        shoot("share-light")
        compose.onNodeWithText("Send 1 Margin").performClick()
        compose.waitForIdle()
        assertEquals(listOf("margin-1"), fakes.sharing.lastRequest!!.margins.map { it.id })
    }

    @Test fun nothingTickedSendsNothing() {
        share()
        compose.onNodeWithText("At 12:34 \u00B7 included").performClick()
        compose.onNodeWithText("Send 0 Margins").assertIsNotEnabled()
    }

    @Test fun aRecordingThatHasGoneSaysSoInsteadOfOfferingIt() {
        recordingPath = "/nowhere/margin.m4a"
        share()
        compose.onNodeWithText("Recording not found", substring = true).assertExists()
        compose.onNodeWithText("Sends your recording and the words").assertDoesNotExist()
        shoot("share-missing-recording")
    }

    @Test fun moreThanAFileHoldsCannotBeSent() {
        copies = 51
        share()
        compose.onNodeWithText("Untick 1", substring = true).assertExists()
        compose.onNodeWithText("Send 51 Margins").assertIsNotEnabled()
    }

    @Test fun ticksSurviveTurningThePhone() {
        val restoring = StateRestorationTester(compose)
        restoring.setContent { SpokenMarginsTheme(false) { ShareScreen(services, FakeNavigator(), "item-episode", emptyList()) } }
        compose.waitForIdle()
        compose.onNodeWithText("At 12:34 \u00B7 included").performClick()
        restoring.emulateSavedInstanceStateRestore()
        compose.waitForIdle()
        compose.onNodeWithText("At 12:34 \u00B7 left out").assertExists()
    }

    @Test fun shareDark() { share(dark = true); shoot("share-dark") }
    @Test fun shareLarge() { share(scale = 2f); shoot("share-large") }
    @Test fun settingsLight() { settings(); shoot("friends-backup-light") }
    @Test fun settingsDark() { settings(dark = true); shoot("friends-backup-dark") }
    @Test fun settingsLarge() { settings(scale = 2f); shoot("friends-backup-large") }
}
