package com.spokenmargins.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.isHeading
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.DoublePress
import com.spokenmargins.contracts.HelpTopic
import com.spokenmargins.contracts.SettingsRepository
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.StorageCategory
import com.spokenmargins.contracts.StorageReport
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import androidx.compose.material3.Surface
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

private class Measured(private val base: SettingsRepository) : SettingsRepository by base {
    var cleared = 0
    var rulesFail = false
    var updateFails = false
    override suspend fun update(change: (AppSettings) -> AppSettings) {
        if (updateFails) throw java.io.IOException("No space left on device")
        base.update(change)
    }
    override suspend fun rules() = if (rulesFail) error("the core did not answer") else base.rules().copy(
        footnoteCaption = "Where cited: a footnote is read right after the sentence that points to it.",
        friendHelp = listOf(HelpTopic("Do I need the app?", "No. A link plays in any web browser.")),
    )
    override suspend fun storage() = StorageReport(
        420_000_000, 1_300_000_000,
        listOf(StorageCategory("Library", 20_000_000), StorageCategory("Margins and recordings", 400_000_000),
            StorageCategory("Downloaded voices", 1_300_000_000)))
    override suspend fun clearCache() { cleared++ }
    override suspend fun advanceGuide(event: String) = base.advanceGuide(event)
    override suspend fun diagnostics(extra: Map<String, String>, playbackStatus: String) = base.diagnostics(extra, playbackStatus)
}

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp-xxhdpi")
class SettingsScreensTest {
    @get:Rule val compose = createComposeRule()

    private val fakes = FakeServices()
    private val measured = Measured(fakes.settings)
    private val services = object : Services by fakes { override val settings = measured }
    private val navigator = FakeNavigator()

    private fun show(dark: Boolean = false, content: @Composable () -> Unit) =
        compose.setContent { SpokenMarginsTheme(dark) { Surface { content() } } }

    private fun current() = runBlocking { fakes.settings.settings.value }

    @Test fun theSixSectionsOpen() {
        show { SettingsScreen(services, navigator) }
        for ((row, inside) in listOf(
            "Notes & Files" to "Export Margins", "Listening" to "Headphone double-press", "Storage" to "Recently deleted",
            "Privacy" to "Your name", "Help & Diagnostics" to "Share diagnostics", "About" to "Terms of Use",
        )) {
            compose.onNodeWithText(row).performClick()
            compose.onNodeWithText(inside).performScrollTo().assertIsDisplayed()
            compose.onNodeWithContentDescription("Back").performClick()
        }
    }

    @Test fun aChoiceAndASwitchAreSaved() {
        show { SettingsScreen(services, navigator, Pages.LISTENING) }
        compose.onNodeWithText("Headphone double-press").performScrollTo().performClick()
        compose.onNodeWithText("Mark this place").performClick()
        compose.onNodeWithText("Write out spoken Margins").performScrollTo().assertIsOn().performClick()
        compose.onNodeWithText("Write out spoken Margins").assertIsOff()
        assertEquals(DoublePress.MarkPlace, current().doublePress)
        assertEquals(false, current().transcribeMargins)
    }

    @Test fun clearingAsksFirstAndKeepsTheEpisodeBeingHeard() {
        runBlocking {
            fakes.library.download(fakes.library.items.value[0].id)
            fakes.library.download("item-episode") // the one the fake player is playing
        }
        show { SettingsScreen(services, navigator, Pages.STORAGE) }
        compose.onNodeWithText("Clear downloads and temporary files").performScrollTo().performClick()
        assertEquals(0, measured.cleared)
        compose.onNodeWithText("Clear").performClick()
        compose.waitForIdle()
        assertEquals(1, measured.cleared)
        assertEquals(listOf("item-episode"), fakes.library.items.value.filter { it.downloaded }.map { it.id })
    }

    @Test fun deletingForGoodNeedsASecondTap() {
        runBlocking { fakes.library.moveToTrash(listOf("item-paper")) }
        show { SettingsScreen(services, navigator, Pages.STORAGE) }
        compose.onNodeWithContentDescription("Delete Attention in noisy rooms for good").performScrollTo().performClick()
        assertEquals(1, fakes.library.trash.value.size)
        compose.onNodeWithText("Cancel").performClick()
        assertEquals(1, fakes.library.trash.value.size)
        compose.onNodeWithContentDescription("Restore Attention in noisy rooms").performScrollTo().performClick()
        compose.waitForIdle()
        assertTrue(fakes.library.items.value.any { it.id == "item-paper" })
    }

    @Test fun aPhoneVoiceWithNothingToReadWithIsNotCalledReady() {
        fakes.narration.voices.value = listOf(
            com.spokenmargins.contracts.Voice("system", "Phone voice", com.spokenmargins.contracts.Voice.Engine.System,
                com.spokenmargins.contracts.Voice.State.Unavailable),
        )
        fakes.narration.selected.value = fakes.narration.voices.value.single()
        show { VoicesScreen(services, navigator) }
        compose.onNodeWithText("No offline voice on this phone", substring = true).assertExists()
        compose.onNodeWithText("Reading to you").assertDoesNotExist()
        compose.onNodeWithText("Ready").assertDoesNotExist()
        compose.onNodeWithContentDescription("Hear a sample of Phone voice").assertDoesNotExist()
    }

    @Test fun aRefusedDownloadSaysWhyUnderTheVoiceAskedFor() {
        val why = "This phone doesn't have the memory for a downloaded voice."
        val words = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
        val refusing = object : Services by services {
            override val narration = object : com.spokenmargins.contracts.NarrationEngine by fakes.narration {
                override val notice = words
                override suspend fun download(voiceId: String) { words.value = why }
            }
        }
        runBlocking { fakes.settings.update { it.copy(termsAcceptedVersion = "1.0") } }
        fakes.narration.voices.value = fakes.narration.voices.value.map { it.copy(downloadBytes = 0) }
        show { VoicesScreen(refusing, navigator) }
        compose.onNodeWithText(why).assertDoesNotExist()
        compose.onNodeWithText("Download James").performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNodeWithText(why).assertExists()
    }

    @Test fun jamesWaitsForTheTerms() {
        show { VoicesScreen(services, navigator) }
        compose.onNodeWithText("Download James").performScrollTo().performClick()
        compose.onNodeWithText("Agree and Enable On-Device Voice").performScrollTo()
        assertEquals("NotDownloaded", fakes.narration.voices.value.first { it.id == "james" }.state.name)
        compose.onNodeWithText("Keep my current voice").performScrollTo().performClick()
        assertEquals(null, current().termsAcceptedVersion)
        compose.onNodeWithText("Download James").performScrollTo().performClick()
        compose.onNodeWithText("Agree and Enable On-Device Voice").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals("1.0", current().termsAcceptedVersion)
    }

    @Test fun jamesStaysBehindTheTermsWhenTheRulesCannotBeRead() {
        measured.rulesFail = true
        show { VoicesScreen(services, navigator) }
        compose.onNodeWithText("Download James").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals("NotDownloaded", fakes.narration.voices.value.first { it.id == "james" }.state.name)
        compose.onNodeWithText("Keep my current voice").assertDoesNotExist()
        compose.onNodeWithText("Terms of Use").assertIsDisplayed()
    }

    @Test fun aLargeDownloadAsksOnMobileDataWhenTheRulesCannotBeRead() {
        measured.rulesFail = true
        runBlocking { fakes.settings.update { it.copy(termsAcceptedVersion = "1.0") } }
        fakes.narration.voices.value = fakes.narration.voices.value.map {
            if (it.id == "james") it.copy(engine = com.spokenmargins.contracts.Voice.Engine.Kokoro) else it
        }
        show { VoicesScreen(services, navigator) }
        compose.onNodeWithText("Download James").performScrollTo().performClick()
        compose.onNodeWithText("Download James without Wi-Fi?").assertIsDisplayed()
    }

    @Test fun onlyThePlayersSpeedsAreOfferedAndItsSpeedIsShown() {
        assertEquals(listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f), SpeedChoices)
        fakes.player.setSpeed(1.75f)
        show { SettingsScreen(services, navigator, Pages.LISTENING) }
        compose.onNodeWithText("1.75×").performScrollTo().assertIsDisplayed()
    }

    @Test fun aRestoreTheLibraryRefusesSaysSoAndDoesNotCrash() {
        runBlocking { fakes.library.moveToTrash(listOf("item-paper")) }
        val refusing = object : Services by services {
            override val library = object : com.spokenmargins.contracts.LibraryRepository by fakes.library {
                override suspend fun restore(ids: List<String>): Unit = error("That item is already gone.")
            }
        }
        show { SettingsScreen(refusing, navigator, Pages.STORAGE) }
        compose.onNodeWithContentDescription("Restore Attention in noisy rooms").performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNodeWithText("That item is already gone.", substring = true).assertIsDisplayed()
    }

    @Test fun aSettingThatCannotBeSavedSaysSoAndDoesNotCrash() {
        measured.updateFails = true
        show { SettingsScreen(services, navigator, Pages.LISTENING) }
        compose.onNodeWithText("Write out spoken Margins").performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNodeWithText("That setting couldn’t be saved", substring = true).assertExists()
    }

    @Test fun theTermsAndEveryLicenceShipInTheApp() {
        val context = RuntimeEnvironment.getApplication()
        val terms = assetText(context, TERMS_FILE)!!
        assertTrue(terms.contains("Version 1.2"))
        for (iPhoneOnly in listOf("Apple Standard", "EULA", "iOS", "App Store Usage", "Support & Privacy")) {
            assertTrue(iPhoneOnly, iPhoneOnly !in terms)
        }
        for (licence in Licences) assertTrue(licence.file, !assetText(context, licence.file).isNullOrBlank())
    }

    @Test @Config(qualifiers = "w320dp-h568dp-xhdpi")
    fun atDoubleTextOnASmallPhoneTheLastThingOnEachPageCanBeReached() {
        RuntimeEnvironment.setFontScale(2f)
        var page by mutableStateOf("")
        show { key(page) { if (page == "voices") VoicesScreen(services, navigator) else SettingsScreen(services, navigator, page) } }
        for ((shown, last) in listOf(
            Pages.ROOT to "About", Pages.NOTES to "Add from a link or file", Pages.LISTENING to "Download on Wi-Fi only",
            Pages.STORAGE to "Nothing here.", Pages.PRIVACY to "Copyright and DMCA", Pages.HELP to "Support",
            Pages.ABOUT to "Version", Pages.LICENCES to "Sample paper", "voices" to "Downloaded voices run on this phone",
        )) {
            page = shown
            compose.onNodeWithText(last, substring = true).performScrollTo().assertIsDisplayed()
            compose.onRoot().captureRoboImage("build/outputs/roborazzi/small-large-${shown.ifEmpty { "root" }.replace('/', '-')}-end.png")
        }
        page = Pages.TERMS
        compose.onNodeWithText("Agree and Enable On-Device Voice").performScrollTo().assertIsDisplayed()
    }

    @Test fun theTermsReadByParagraphWithHeadings() {
        show { SettingsScreen(services, navigator, Pages.TERMS) }
        compose.onNodeWithText("3. On-device synthesized voice").assert(isHeading())
        compose.onNodeWithText("8. Support").assert(isHeading())
    }

    // Screenshots: light, dark and 200% text for every screen.

    private val screens: List<Pair<String, @Composable () -> Unit>> = listOf(
        "settings" to { SettingsScreen(services, navigator) },
        "notes" to { SettingsScreen(services, navigator, Pages.NOTES) },
        "listening" to { SettingsScreen(services, navigator, Pages.LISTENING) },
        "storage" to { SettingsScreen(services, navigator, Pages.STORAGE) },
        "privacy" to { SettingsScreen(services, navigator, Pages.PRIVACY) },
        "help" to { SettingsScreen(services, navigator, Pages.HELP) },
        "about" to { SettingsScreen(services, navigator, Pages.ABOUT) },
        "terms" to { SettingsScreen(services, navigator, Pages.TERMS) },
        "licences" to { SettingsScreen(services, navigator, Pages.LICENCES) },
        "voices" to { VoicesScreen(services, navigator) },
        "licence" to { LicencePage(Licences.first().file) {} },
    )

    private fun shoot(name: String, dark: Boolean = false, scale: Float = 1f) {
        RuntimeEnvironment.setFontScale(scale)
        val (_, screen) = screens.first { it.first == name }
        show(dark, screen)
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name-${if (dark) "dark" else if (scale > 1) "large" else "light"}.png")
    }

    @Test fun settingsLight() = shoot("settings")
    @Test fun settingsDark() = shoot("settings", dark = true)
    @Test fun settingsLarge() = shoot("settings", scale = 2f)
    @Test fun notesLight() = shoot("notes")
    @Test fun notesDark() = shoot("notes", dark = true)
    @Test fun notesLarge() = shoot("notes", scale = 2f)
    @Test fun listeningLight() = shoot("listening")
    @Test fun listeningDark() = shoot("listening", dark = true)
    @Test fun listeningLarge() = shoot("listening", scale = 2f)
    @Test fun storageLight() = shoot("storage")
    @Test fun storageDark() = shoot("storage", dark = true)
    @Test fun storageLarge() = shoot("storage", scale = 2f)
    @Test fun privacyLight() = shoot("privacy")
    @Test fun privacyDark() = shoot("privacy", dark = true)
    @Test fun privacyLarge() = shoot("privacy", scale = 2f)
    @Test fun helpLight() = shoot("help")
    @Test fun helpDark() = shoot("help", dark = true)
    @Test fun helpLarge() = shoot("help", scale = 2f)
    @Test fun aboutLight() = shoot("about")
    @Test fun aboutDark() = shoot("about", dark = true)
    @Test fun aboutLarge() = shoot("about", scale = 2f)
    @Test fun termsLight() = shoot("terms")
    @Test fun termsDark() = shoot("terms", dark = true)
    @Test fun termsLarge() = shoot("terms", scale = 2f)
    @Test fun licencesLight() = shoot("licences")
    @Test fun licencesDark() = shoot("licences", dark = true)
    @Test fun licencesLarge() = shoot("licences", scale = 2f)
    @Test fun voicesLight() = shoot("voices")
    @Test fun voicesDark() = shoot("voices", dark = true)
    @Test fun voicesLarge() = shoot("voices", scale = 2f)
    @Test fun licenceLight() = shoot("licence")
    @Test fun licenceDark() = shoot("licence", dark = true)
    @Test fun licenceLarge() = shoot("licence", scale = 2f)
}
