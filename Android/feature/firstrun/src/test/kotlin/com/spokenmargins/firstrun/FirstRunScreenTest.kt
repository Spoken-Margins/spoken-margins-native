package com.spokenmargins.firstrun

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.material3.Surface
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.EpisodeChoice
import com.spokenmargins.contracts.GuideState
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SettingsRepository
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.contracts.fakes.Samples
import com.spokenmargins.design.SpokenMarginsTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp-xxhdpi")
class FirstRunScreenTest {
    @get:Rule val compose = createComposeRule()

    private val fakes = FakeServices()
    private val navigator = FakeNavigator()
    private val asked = mutableListOf<ImportRequest>()
    private var answer: (ImportRequest) -> ImportResult = { ImportResult.Added("item-article") }
    private val events = mutableListOf<String>()
    private var saveFails = false

    private val services = object : Services by fakes {
        override val importer = object : Importer {
            override suspend fun import(request: ImportRequest) = answer(request).also { asked += request }
        }
        override val settings = object : SettingsRepository by fakes.settings {
            override suspend fun update(change: (AppSettings) -> AppSettings) {
                if (saveFails) throw java.io.IOException("No space left on device")
                fakes.settings.update(change)
            }
            override suspend fun advanceGuide(event: String): GuideState {
                events += event
                return GuideState("pick", "Guided start · 1 of 3", "Guided start, step 1 of 3")
            }
        }
    }

    private fun newListener() = runBlocking {
        fakes.library.items.value = emptyList()
        fakes.settings.update { it.copy(firstRunDone = false) }
    }

    private fun show(start: Step = Step.Pick, dark: Boolean = false, offline: Boolean = false) =
        compose.setContent { SpokenMarginsTheme(dark) { Surface { FirstRunScreen(services, navigator, start) { offline } } } }

    private val done get() = fakes.settings.settings.value.firstRunDone

    @Test fun skipLeavesAndDoesNotComeBack() {
        newListener()
        show()
        compose.onNodeWithContentDescription("Skip the guide").performClick()
        compose.waitForIdle()
        assertTrue(done)
        assertEquals(listOf("started", "finish"), events)
        assertEquals(listOf("back"), navigator.calls)
    }

    @Test fun skipStillLeavesWhenNothingCanBeSaved() {
        newListener()
        saveFails = true
        show()
        compose.onNodeWithContentDescription("Skip the guide").performClick()
        compose.waitForIdle()
        assertEquals(listOf("back"), navigator.calls)
    }

    @Test fun aSharedPageIsOfferedFirstAndPlays() {
        fakes.library.items.value = listOf(Samples.article)
        runBlocking { fakes.settings.update { it.copy(firstRunDone = false) } }
        show()
        compose.onNodeWithText("You sent this").assertIsDisplayed()
        compose.onNodeWithContentDescription("Play ${Samples.article.title}").performClick()
        compose.waitForIdle()
        assertEquals(Samples.article.id, fakes.player.state.value.itemId)
        assertEquals(listOf("back", "nowPlaying"), navigator.calls)
        assertTrue(done)
    }

    @Test fun aPodcastSearchPlaysTheNewestEpisode() {
        newListener()
        show()
        compose.onNodeWithText("A podcast").performClick()
        compose.onNodeWithText("Name of a show").performTextInput("salt")
        compose.onNodeWithText("Search").performClick()
        compose.onNodeWithContentDescription("Listen to Long Now Radio").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(Samples.episode.id, fakes.player.state.value.itemId)
        assertEquals("soundStarted", events.last())
        assertTrue(done)
    }

    private fun copyToClipboard(text: String) = RuntimeEnvironment.getApplication()
        .getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("", text))

    @Test fun pasteSaysWhenItIsNotALink() {
        newListener()
        copyToClipboard("a grocery list")
        show(Step.Article)
        compose.onNodeWithText("Paste").performClick()
        compose.onNodeWithText("That wasn’t a link", substring = true).assertIsDisplayed()
        assertTrue(asked.isEmpty())
        assertTrue(!done)
    }

    @Test fun aFailedImportStaysAndSaysWhy() {
        newListener()
        answer = { ImportResult.Failed("That page needs a sign in.") }
        copyToClipboard("Read this: https://example.com/a.")
        show(Step.Article)
        compose.onNodeWithText("Paste").performClick()
        compose.onNodeWithText("That page needs a sign in.").assertIsDisplayed()
        assertEquals(ImportRequest.Link("https://example.com/a"), asked.single())
        assertTrue(navigator.calls.isEmpty())
        assertTrue(!done)
    }

    @Test fun aLinkWithSeveralEpisodesAsksWhichOne() {
        newListener()
        val episode = EpisodeChoice("https://example.com/two.mp3", "Part two", "Long Now Radio", durationMs = 61_000, confidence = 0.9)
        answer = {
            if ((it as ImportRequest.Link).audioURL == null) ImportResult.Choose(it.url, listOf(episode))
            else ImportResult.Added("item-article")
        }
        copyToClipboard("https://example.com/show")
        show(Step.Article)
        compose.onNodeWithText("Paste").performClick()
        compose.onNodeWithText("Choose the matching episode").performScrollTo().assertIsDisplayed()
        assertTrue(!done)
        compose.onNodeWithText("Part two").performScrollTo()
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/episodes-light.png")
        compose.onNodeWithText("Part two").performClick()
        compose.waitForIdle()
        assertEquals(ImportRequest.Link("https://example.com/show", episode.audioURL), asked.last())
        assertEquals(listOf("back", "nowPlaying"), navigator.calls)
        assertTrue(done)
    }

    @Test fun aFriendsLinkOpensItsArrival() {
        newListener()
        answer = { ImportResult.Packet("/tmp/friend.spokenmargins") }
        copyToClipboard("https://app.spokenmargins.com/s/abc")
        show(Step.Article)
        compose.onNodeWithText("Paste").performClick()
        compose.waitForIdle()
        assertEquals(listOf("back", "packet:/tmp/friend.spokenmargins"), navigator.calls)
    }

    @Test fun theSamplePaperShipsAndImports() {
        newListener()
        show(Step.Document)
        compose.onNodeWithText("Try a sample paper").performScrollTo().performClick()
        compose.waitUntil(5_000) { done }
        val request = asked.single() as ImportRequest.File
        assertTrue(java.io.File(request.path).length() > 100_000)
    }

    @Test fun howItWorksPlaysTheRecordingOrItsText() {
        newListener()
        answer = { if (it is ImportRequest.File) ImportResult.Failed("no audio files") else ImportResult.Added("item-article") }
        show()
        compose.onNodeWithText("How it works").performScrollTo().performClick()
        compose.waitUntil(5_000) { done }
        val text = asked.last() as ImportRequest.PlainText
        assertTrue(text.text.startsWith("## What this is"))
        assertNull((asked.first() as ImportRequest.File).path.takeIf { !java.io.File(it).exists() })
    }

    @Test fun offlineSaysWhatStillWorks() {
        newListener()
        show(offline = true)
        compose.onNodeWithText("Offline. A PDF and How it works still work.").assertIsDisplayed()
        compose.onNodeWithText("A podcast").assertIsNotEnabled()
        compose.onNodeWithText("A PDF or doc").assertIsEnabled()
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/offline-light.png")
    }

    @Test fun linksAreFoundInPastedText() {
        for ((pasted, link) in listOf(
            "https://example.com/a" to "https://example.com/a", "  HTTPS://Example.com/A \n" to "HTTPS://Example.com/A",
            "see (https://example.com/a)." to "https://example.com/a", "https://example.com/a?q=1&r=2#s" to "https://example.com/a?q=1&r=2#s",
            "https://example.com/café" to "https://example.com/café", "example.com" to null, "ftp://example.com" to null, "" to null, null to null,
        )) assertEquals(pasted, link, linkIn(pasted))
    }

    @Test @Config(qualifiers = "w320dp-h568dp-xhdpi")
    fun atDoubleTextOnASmallPhoneEveryTileCanBeReached() {
        newListener()
        RuntimeEnvironment.setFontScale(2f)
        show(offline = true)
        for (title in listOf("A podcast", "An article", "A PDF or doc", "How it works")) {
            compose.onNodeWithText(title).performScrollTo().assertIsDisplayed()
        }
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/small-large-pick-end.png")
    }

    private fun shoot(step: Step, name: String, dark: Boolean = false, scale: Float = 1f, arrival: Boolean = false) {
        newListener()
        if (arrival) fakes.library.items.value = listOf(Samples.article)
        RuntimeEnvironment.setFontScale(scale)
        show(step, dark)
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name-${if (dark) "dark" else if (scale > 1) "large" else "light"}.png")
    }

    @Test fun pickLight() = shoot(Step.Pick, "pick")
    @Test fun pickDark() = shoot(Step.Pick, "pick", dark = true)
    @Test fun pickLarge() = shoot(Step.Pick, "pick", scale = 2f)
    @Test fun arrivalLight() = shoot(Step.Pick, "arrival", arrival = true)
    @Test fun arrivalDark() = shoot(Step.Pick, "arrival", arrival = true, dark = true)
    @Test fun arrivalLarge() = shoot(Step.Pick, "arrival", arrival = true, scale = 2f)
    @Test fun podcastLight() = shoot(Step.Podcast, "podcast")
    @Test fun podcastDark() = shoot(Step.Podcast, "podcast", dark = true)
    @Test fun podcastLarge() = shoot(Step.Podcast, "podcast", scale = 2f)
    @Test fun articleLight() = shoot(Step.Article, "article")
    @Test fun articleDark() = shoot(Step.Article, "article", dark = true)
    @Test fun articleLarge() = shoot(Step.Article, "article", scale = 2f)
    @Test fun documentLight() = shoot(Step.Document, "document")
    @Test fun documentDark() = shoot(Step.Document, "document", dark = true)
    @Test fun documentLarge() = shoot(Step.Document, "document", scale = 2f)
}
