package com.spokenmargins.notes

import com.spokenmargins.contracts.TidyNote
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.Density
import com.github.takahirom.roborazzi.captureRoboImage
import com.spokenmargins.contracts.NotesRepository
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h1700dp-xhdpi")
class NotesScreensTest {
    @get:Rule val compose = createComposeRule()

    private val notes = FakeNotes()
    private val services = object : Services by FakeServices() {
        override val notes: NotesRepository = this@NotesScreensTest.notes
    }

    private fun show(page: Page) {
        compose.setContent { SpokenMarginsTheme { ExportPage(page, services, FakeNavigator()) {} } }
        compose.waitForIdle()
    }

    /** One picture each in light, dark and at twice the font size. */
    private fun pictures(name: String, page: Page, prepare: () -> Unit = {}) {
        var variant by mutableStateOf(0)
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, if (variant == 2) 2f else 1f)) {
                SpokenMarginsTheme(dark = variant == 1) { ExportPage(page, services, FakeNavigator()) {} }
            }
        }
        compose.waitForIdle()
        prepare()
        for ((index, suffix) in listOf("light", "dark", "large").withIndex()) {
            variant = index
            compose.waitForIdle()
            compose.onRoot().captureRoboImage("build/outputs/roborazzi/$name-$suffix.png")
        }
    }

    private fun pickItem() {
        compose.onNodeWithText("Tides and timekeeping").performClick()
        compose.waitForIdle()
    }

    @Test fun home() = pictures("notes-home", Page.Home)
    @Test fun exportItem() = pictures("notes-export", Page.Export, ::pickItem)
    @Test fun folders() = pictures("notes-folders", Page.Folders)
    @Test fun apps() = pictures("notes-apps", Page.Apps)
    @Test fun comments() = pictures("notes-comments", Page.Comments, ::pickItem)
    @Test fun transcript() = pictures("notes-transcript", Page.Transcript)
    @Test fun aiRules() = pictures("notes-ai-rules", Page.Ai)
    @Test fun aiBrief() = pictures("notes-ai-brief", Page.Ai) {
        compose.onNodeWithText("Ask for things to hear").performClick()
    }

    @Test fun aiTidy() = pictures("notes-ai-tidy", Page.Ai) {
        notes.tidy = TidyNote(
            "The brief lists the names and links of 12 of the 13 shows you follow. 1 private feed is left out: " +
                "its link works like a password. Left out: Supporters Hour.", canCopy = true)
        compose.onNodeWithText("Ask for things to hear").performClick()
        compose.onNodeWithText("Tidy my shows").performClick()
    }

    @Test fun tidyWithOnlyPrivateShowsCannotBeCopied() {
        notes.tidy = TidyNote("All your shows are private feeds.", canCopy = false)
        show(Page.Ai)
        compose.onNodeWithText("Ask for things to hear").performClick()
        compose.onNodeWithText("Tidy my shows").performClick()
        compose.onNodeWithText("Which of your shows go together?").performTextInput("Science")
        compose.onNodeWithText("All your shows are private feeds.").assertExists()
        compose.onNodeWithText("1. Copy brief to my AI").assertIsNotEnabled()
    }

    @Test fun aRuleIsTurnedOnOnlyWhenTapped() {
        show(Page.Ai)
        assertEquals(emptyList<String>(), notes.calls)
        compose.onNodeWithText("Turn on").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("on:r1"), notes.calls)
    }

    @Test fun removingAFolderAsksFirst() {
        show(Page.Folders)
        compose.onAllNodesWithText("Remove")[0].performScrollTo().performClick()
        compose.onNodeWithText("Keep").performClick()
        compose.waitForIdle()
        assertEquals(emptyList<String>(), notes.calls)
        compose.onAllNodesWithText("Remove")[0].performClick()
        compose.onAllNodesWithText("Remove").filterToOne(hasAnyAncestor(isDialog())).performClick()
        compose.waitForIdle()
        assertEquals(listOf("remove:f1"), notes.calls)
    }

    @Test fun aLeftOutMarginIsNotCounted() {
        show(Page.Comments)
        pickItem()
        compose.onNodeWithText("Share a copy with 1 comment").assertIsEnabled()
        compose.onNodeWithText("Lovely opening line.").performClick()
        compose.onNodeWithText("Share a copy with 0 comments").assertIsNotEnabled()
    }

    @Test fun changingAChoiceWhileTheExportBuildsSaysNothing() {
        notes.holdFirstExport = true
        show(Page.Export)
        pickItem()
        compose.onNodeWithText("Listening map").performClick()
        compose.waitForIdle()
        compose.onAllNodesWithContentDescription("Dismiss").assertCountEquals(0)
    }
}
