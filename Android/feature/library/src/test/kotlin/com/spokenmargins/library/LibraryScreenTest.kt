package com.spokenmargins.library

import android.content.Context
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelectable
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.compose.ui.test.swipeRight
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.test.core.app.ApplicationProvider
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.Samples
import com.spokenmargins.design.SpokenMarginsTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w400dp-h900dp")
class LibraryScreenTest {
    @get:Rule val compose = createComposeRule()
    private val services = QueryingServices()
    private val navigator = FakeNavigator()

    @Before fun forgetChoices() {
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("library", Context.MODE_PRIVATE).edit().clear().commit()
    }

    private fun library() = compose.setContent { SpokenMarginsTheme { LibraryScreen(services, navigator) } }
    private fun item(id: String) = compose.setContent { SpokenMarginsTheme { ItemScreen(services, navigator, id) } }
    private fun titles() = services.fakes.library.items.value.map { it.title }
    private fun tap(text: String) = compose.onNodeWithText(text).performClick()
    private fun tapLabel(label: String) = compose.onNodeWithContentDescription(label).performClick()
    private fun showAllItems() = tap("All items")
    private fun row(title: String) = compose.onNode(hasContentDescription("$title.", substring = true))

    @Test fun finishedItemsAreHiddenUntilShown() {
        library()
        row(Samples.paper.title).assertDoesNotExist()
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("1 finished hidden"))
        tap("Show")
        row(Samples.paper.title).assertIsDisplayed()
    }

    @Test fun aCollectionStandsForItsItemsAndOpens() {
        library()
        row(Samples.article.title).assertDoesNotExist()
        tap("Sea things")
        row(Samples.article.title).assertIsDisplayed()
        tap("Continue")
        compose.waitForIdle()
        assertEquals(Samples.article.id, services.player.state.value.itemId)
        assertEquals(listOf(Samples.episode.id), services.player.state.value.queue)
    }

    @Test fun swipeLeftDeletesAndUndoBringsItBack() {
        library()
        showAllItems()
        row(Samples.article.title).performTouchInput { swipeLeft() }
        compose.waitForIdle()
        assertTrue(Samples.article.title !in titles())
        tap("Undo")
        compose.waitForIdle()
        assertTrue(Samples.article.title in titles())
    }

    @Test fun swipeRightMarksFinished() {
        library()
        showAllItems()
        row(Samples.article.title).performTouchInput { swipeRight() }
        compose.waitForIdle()
        assertTrue(services.fakes.library.items.value.single { it.id == Samples.article.id }.finished)
    }

    @Test fun selectModeActsOnEveryTickedItem() {
        library()
        showAllItems()
        tapLabel("Library options")
        tap("Select items")
        tap("Select all")
        tapLabel("Move to Recently Deleted")
        compose.waitForIdle()
        assertEquals(listOf(Samples.paper.title), titles())
    }

    @Test fun recentlyDeletedRestoresAndAsksBeforeForever() {
        kotlinx.coroutines.runBlocking { services.library.moveToTrash(listOf(Samples.article.id, Samples.episode.id)) }
        library()
        tapLabel("Library options")
        tap("Recently Deleted")
        tapLabel("Restore ${Samples.article.title}")
        compose.waitForIdle()
        assertTrue(Samples.article.title in titles())
        tapLabel("Delete ${Samples.episode.title} forever")
        assertEquals(1, services.fakes.library.trash.value.size)
        compose.onAllNodesWithText("Delete forever")[1].performClick()
        compose.waitForIdle()
        assertTrue(services.fakes.library.trash.value.isEmpty())
    }

    @Test fun aChosenSortIsWhatTheLibraryIsAsked() {
        library()
        tap("Recently Added")
        tap("Recently Listened")
        compose.waitForIdle()
        assertEquals(com.spokenmargins.contracts.LibraryQuery.Sort.RecentlyListened, services.library.asked.last().sort)
    }

    @Test fun searchNarrowsAndTheRowOpensTheItem() {
        library()
        compose.onNodeWithText("Search title, source, author, or friend").performTextInput("salt")
        row(Samples.episode.title).performClick()
        assertEquals(listOf("item:${Samples.episode.id}"), navigator.calls)
    }

    @Test fun theRowPlaysWithoutOpening() {
        library()
        showAllItems()
        tapLabel("Start ${Samples.article.title}")
        compose.waitForIdle()
        assertEquals(Samples.article.id, services.player.state.value.itemId)
        assertTrue(navigator.calls.isEmpty())
    }

    @Test fun itemPageSharesTheListenersOwnMargins() {
        item(Samples.episode.id)
        tapLabel("Share Margins")
        assertEquals(listOf("share:${Samples.episode.id}:margin-1"), navigator.calls)
    }

    @Test fun itemPageSkipsToAFriendsMargins() {
        item(Samples.episode.id)
        tap("Skip to Sam's Margins · 1 min")
        compose.waitForIdle()
        assertEquals("margin-2", services.player.state.value.playingMarginId)
    }

    @Test fun itemPageFindsAPhraseAndPlaysFromIt() {
        item(Samples.article.id)
        tap("Find in text")
        compose.onNodeWithText("Find in text", substring = false, useUnmergedTree = false)
        compose.onNode(androidx.compose.ui.test.hasSetTextAction()).performTextInput("first clock")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("first clock", substring = true).fetchSemanticsNodes().size > 1 }
        compose.onAllNodesWithText("The sea was the first clock", substring = true)[0].performClick()
        compose.waitForIdle()
        assertEquals(Samples.article.id, services.player.state.value.itemId)
    }

    private fun queue(vararg ids: String) = services.player.setQueue(ids.toList())

    @Test fun theQueueIsReorderedByDraggingItsHandle() {
        queue(Samples.article.id, Samples.episode.id)
        library()
        compose.onNodeWithText("Play queue · 2").performClick()
        compose.onNodeWithContentDescription("Drag to reorder ${Samples.article.title}", useUnmergedTree = true).performTouchInput {
            down(center)
            repeat(10) { moveBy(androidx.compose.ui.geometry.Offset(0f, height * 0.6f)) }
            up()
        }
        compose.waitForIdle()
        assertEquals(listOf(Samples.episode.id, Samples.article.id), services.player.state.value.queue)
    }

    @Test fun clearingTheQueueAsksFirst() {
        queue(Samples.article.id)
        library()
        compose.onNodeWithText("Play queue · 1").performClick()
        tap("Clear")
        assertEquals(1, services.player.state.value.queue.size)
        tap("Clear queue")
        compose.waitForIdle()
        assertTrue(services.player.state.value.queue.isEmpty())
    }

    @Test fun aPastSessionResumesWhereItStood() {
        item(Samples.episode.id)
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("Listening sessions"))
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("60% · at 25:00 · 2 Margins"))
        compose.onNodeWithContentDescription("Resume this session", substring = true).performClick()
        compose.waitForIdle()
        assertEquals(1_500_000L, services.player.state.value.positionMs)
    }

    @Test fun aDeletedItemSaysSo() {
        item("nothing")
        compose.onNodeWithText("Not in your Library").assertIsDisplayed()
    }

    @Test @Config(qualifiers = "w320dp-h640dp-xhdpi") @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun theTwoSegmentNamesStayWholeAtTheLargestText() {
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, 2f)) {
                SpokenMarginsTheme { LibraryScreen(services, navigator) }
            }
        }
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("All items"))
        for (name in listOf("Collections", "All items")) assertWhole(name)
    }

    /** A name too long for its one line loses its end without saying so, so ask where the line stops. */
    private fun assertWhole(name: String) {
        val layouts = mutableListOf<TextLayoutResult>()
        compose.onNode(hasText(name) and hasAnyAncestor(isSelectable()), useUnmergedTree = true)
            .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
        assertEquals("$name breaks", 1, layouts.single().lineCount)
        assertEquals("$name is cut", name.length, layouts.single().getLineEnd(0, visibleEnd = true))
    }
}
