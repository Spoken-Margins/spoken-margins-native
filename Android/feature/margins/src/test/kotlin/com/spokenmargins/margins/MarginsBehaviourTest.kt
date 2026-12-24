package com.spokenmargins.margins

import android.Manifest
import android.app.Application
import kotlinx.coroutines.CompletableDeferred
import com.spokenmargins.contracts.StopReason
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.MarginsRepository
import androidx.lifecycle.ViewModelStore
import com.spokenmargins.contracts.WrittenFile
import com.spokenmargins.contracts.NotesRepository
import android.net.Uri
import android.content.Intent
import androidx.compose.runtime.Composable
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ApplicationProvider
import com.spokenmargins.contracts.MarginDraft
import com.spokenmargins.contracts.fakes.FakePlayer
import com.spokenmargins.contracts.PlayerController
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.MarginRecorder
import com.spokenmargins.contracts.RecorderState
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.fakes.FakeNavigator
import com.spokenmargins.contracts.fakes.FakeServices
import com.spokenmargins.design.SpokenMarginsTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Instant

internal class MemoryDrafts : DraftStore {
    val saved = mutableMapOf<String, String>()
    override fun load(key: String) = saved[key].orEmpty()
    override fun save(key: String, text: String) { if (text.isEmpty()) saved.remove(key) else saved[key] = text }
}

internal class MemoryHistory(var history: ListenBackHistory = ListenBackHistory()) : ListenBackStore {
    override fun load() = history
    override fun save(history: ListenBackHistory) { this.history = history }
}

/** A recorder whose state the test drives. */
internal class TestRecorder : MarginRecorder {
    override val state = MutableStateFlow(RecorderState())
    var draft: MarginDraft? = null
    var discarded = 0
    /** Holds the microphone "opening" until completed. */
    var opening: CompletableDeferred<Unit>? = null
    val discardedPaths = mutableListOf<String>()
    override suspend fun discard(path: String) { discardedPaths += path }
    override suspend fun start() { opening?.await(); state.value = RecorderState(recording = true, elapsedMs = 2_000) }
    override suspend fun start(draft: MarginDraft) { this.draft = draft; start() }
    override fun updateDraft(draft: MarginDraft) { this.draft = draft }
    override suspend fun stop() = com.spokenmargins.contracts.RecordedAudio("/fake/new.m4a", 2_000).also { state.value = RecorderState() }
    override suspend fun discard() { discarded++; state.value = RecorderState() }
}

internal fun withRecorder(base: FakeServices, recorder: MarginRecorder) = object : Services by base {
    override val recorder = recorder
}

@RunWith(RobolectricTestRunner::class)
class CaptureTest {
    @get:Rule val compose = createComposeRule()
    private val services = FakeServices()
    private val recorder = TestRecorder()
    private val navigator = FakeNavigator()
    private val drafts = MemoryDrafts()

    private fun show(written: Boolean, replyToId: String? = null): CaptureModel {
        shadowOf(ApplicationProvider.getApplicationContext<Application>()).grantPermissions(Manifest.permission.RECORD_AUDIO)
        val wired = withRecorder(services, recorder)
        val model = CaptureModel(wired, written, replyToId, drafts, CoroutineScope(Dispatchers.Unconfined))
        compose.setContent { SpokenMarginsTheme { CaptureContent(wired, navigator, model) } }
        compose.waitForIdle()
        return model
    }

    private val count get() = services.margins.all.value.size

    @Test fun speakingSavesAtTheHeldPlaceAndResumesOnce() {
        show(written = false)
        assertFalse(services.player.state.value.playing)
        assertEquals(882_000L, recorder.draft!!.place.mediaTimeMs)
        compose.onNodeWithText("Save & resume").performClick()
        compose.waitForIdle()
        val saved = services.margins.all.value.first()
        assertEquals("/fake/new.m4a", saved.audioPath)
        assertEquals(882_000L, saved.place.mediaTimeMs)
        assertTrue(services.player.state.value.playing)
        assertEquals(listOf("back"), navigator.calls)
    }

    @Test fun cancellingARecordingAsksFirstAndKeepingItKeepsIt() {
        show(written = false)
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("Discard this recording?").assertIsDisplayed()
        compose.onNodeWithText("Keep recording").performClick()
        assertEquals(0, recorder.discarded)
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("Discard").performClick()
        compose.waitForIdle()
        assertEquals(1, recorder.discarded)
        assertEquals(3, count)
        assertTrue(services.player.state.value.playing)
    }

    @Test fun whenTheRecorderSavesByItselfTheScreenOnlyCloses() {
        show(written = false)
        services.player.pause()
        recorder.state.value = RecorderState(savedMarginId = "margin-9")
        compose.waitForIdle()
        assertEquals(listOf("back"), navigator.calls)
        assertEquals(3, count)
        // The recorder already resumed; the screen must not do it again.
        assertFalse(services.player.state.value.playing)
    }

    @Test fun stopReplyingReachesTheRecorderAndTheSavedMargin() {
        show(written = false, replyToId = "margin-2")
        assertEquals("margin-2", recorder.draft!!.replyToId)
        compose.onNodeWithContentDescription("Stop replying").performClick()
        // The recorder may save by itself, so it must already know.
        assertNull(recorder.draft!!.replyToId)
        compose.onNodeWithText("Reply to Sam").performClick()
        assertEquals("margin-2", recorder.draft!!.replyToId)
        compose.onNodeWithContentDescription("Stop replying").performClick()
        compose.onNodeWithText("Save & resume").performClick()
        compose.waitForIdle()
        assertNull(services.margins.all.value.first().replyToId)
    }

    @Test fun cancellingWhileTheMicrophoneOpensRecordsNothing() {
        val gate = CompletableDeferred<Unit>()
        recorder.opening = gate
        show(written = false)
        compose.onNodeWithText("Cancel").performClick()
        compose.waitForIdle()
        gate.complete(Unit)
        compose.waitForIdle()
        assertEquals(1, recorder.discarded)
        assertFalse(recorder.state.value.recording)
        assertEquals(3, count)
    }

    @Test fun leavingWhileThePlaceIsStillBeingFoundHandsTheSourceBack() {
        val gate = CompletableDeferred<Unit>()
        val slow = object : PlayerController by services.player {
            override suspend fun beginCapture(): MarginPlace {
                val place = services.player.beginCapture()
                gate.await()
                return place
            }
        }
        val wired = object : Services by services {
            override val player = slow
            override val recorder = this@CaptureTest.recorder
        }
        val model = CaptureModel(wired, false, null, drafts, CoroutineScope(Dispatchers.Unconfined))
        compose.setContent { SpokenMarginsTheme {} }
        compose.waitForIdle()
        assertFalse(services.player.state.value.playing)
        ViewModelStore().apply { put("capture", model) }.clear()
        gate.complete(Unit)
        compose.waitForIdle()
        assertTrue(services.player.state.value.playing)
    }

    @Test fun aScreenTornDownWhileTheMicrophoneOpensClosesIt() {
        val gate = CompletableDeferred<Unit>()
        recorder.opening = gate
        val model = show(written = false)
        ViewModelStore().apply { put("capture", model) }.clear()
        gate.complete(Unit)
        compose.waitForIdle()
        assertFalse(recorder.state.value.recording)
        assertEquals("/fake/new.m4a", services.margins.all.value.first().audioPath)
    }

    @Test fun aMarginTheRecorderIsStoringSaysSavingAndThenWhetherItWasNot() {
        show(written = false)
        recorder.state.value = RecorderState()
        compose.onAllNodesWithText("Saving Margin…").onFirst().assertExists()
        compose.onNodeWithText("Microphone isn't recording").assertDoesNotExist()
        recorder.state.value = RecorderState(stopRequested = StopReason.Phrase)
        compose.onNodeWithText("No Margin was saved").assertExists()
        compose.onNodeWithText("Close").performClick()
        compose.waitForIdle()
        assertEquals(listOf("back"), navigator.calls)
    }

    @Test fun discardingAfterAFailedSaveDeletesTheRecording() {
        val failing = object : MarginsRepository by services.margins {
            override suspend fun addSpoken(itemId: String, place: MarginPlace, audioPath: String, replyToId: String?) =
                error("disk full")
        }
        val wired = object : Services by services {
            override val margins = failing
            override val recorder = this@CaptureTest.recorder
        }
        shadowOf(ApplicationProvider.getApplicationContext<Application>()).grantPermissions(Manifest.permission.RECORD_AUDIO)
        val model = CaptureModel(wired, false, null, drafts, CoroutineScope(Dispatchers.Unconfined))
        compose.setContent { SpokenMarginsTheme { CaptureContent(wired, navigator, model) } }
        compose.onNodeWithText("Save & resume").performClick()
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("Discard").performClick()
        compose.waitForIdle()
        assertEquals(listOf("/fake/new.m4a"), recorder.discardedPaths)
    }

    @Test fun aWrittenDraftSurvivesLeavingAndIsGoneOnceSaved() {
        val model = show(written = true)
        compose.onNodeWithText("Save & resume").assertIsNotEnabled()
        compose.onNodeWithText("Your Margin").performTextInput("Worth keeping")
        assertEquals("Worth keeping", drafts.saved.values.single())
        compose.onNodeWithText("Save & resume").assertIsEnabled().performClick()
        compose.waitForIdle()
        assertEquals("Worth keeping", services.margins.all.value.first().text)
        assertTrue(drafts.saved.isEmpty())
        assertTrue(model.state.value.done)
    }

    @Test fun aReplyIsSavedAtTheAnsweredMarginsPlace() {
        show(written = true, replyToId = "margin-2")
        compose.onNodeWithText("What do you want to say to Sam?").performTextInput("I do")
        compose.onNodeWithText("Save & resume").performClick()
        compose.waitForIdle()
        val reply = services.margins.all.value.first()
        assertEquals("margin-2", reply.replyToId)
        assertEquals(1_310_000L, reply.place.mediaTimeMs)
    }

    @Test fun cancellingARecordingLeavesAnEarlierDraftAlone() {
        drafts.saved["item-episode|"] = "Half a thought"
        show(written = false)
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("Discard").performClick()
        compose.waitForIdle()
        assertEquals("Half a thought", drafts.saved["item-episode|"])
    }

    @Test fun writeInsteadDiscardsOnlyAfterTheListenerSaysSo() {
        show(written = false)
        compose.onNodeWithText("Write instead").performClick()
        compose.onNodeWithText("Discard recording and write").performClick()
        compose.waitForIdle()
        assertEquals(1, recorder.discarded)
        compose.onNodeWithText("Your Margin").assertIsDisplayed()
    }

    @Test fun withNothingPlayingThereIsNothingToSaveAt() {
        services.player.state.value = com.spokenmargins.contracts.PlayerState()
        show(written = false)
        compose.onNodeWithText("Nothing is playing").assertIsDisplayed()
        assertNull(recorder.draft)
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h2000dp")
class MarginScreensTest {
    @get:Rule val compose = createComposeRule()
    private val services = FakeServices()
    private val navigator = FakeNavigator()
    private val history = MemoryHistory()

    private fun show(content: @Composable () -> Unit) {
        compose.setContent { SpokenMarginsTheme { content() } }
    }

    private fun tab() {
        val session = ListenBackSession(services.player, history, CoroutineScope(Dispatchers.Unconfined), { error("not made here") })
        show { MarginsContent(services, navigator, session, Instant.parse("2026-12-24T12:00:00Z")) }
    }

    @Test fun theTabListsMineAndSharedSeparately() {
        tab()
        compose.onNodeWithText("Lovely opening line.").assertExists()
        compose.onNodeWithText("I don't buy this part.").assertDoesNotExist()
        compose.onNodeWithText("Shared · 1 new").performScrollTo().performClick()
        compose.onNodeWithText("I don't buy this part.").assertExists()
    }

    @Test fun tappingARowPlaysItsMomentAndTheChevronOpensIt() {
        tab()
        compose.onNodeWithText("Lovely opening line.", useUnmergedTree = true).performClick()
        compose.waitForIdle()
        assertEquals("item-article", services.player.state.value.itemId)
        compose.onNodeWithContentDescription("Details, Lovely opening line.").performClick()
        assertEquals(listOf("margin:margin-3"), navigator.calls)
    }

    @Test fun deletingAsksThenOffersUndo() {
        show { MarginScreen(services, navigator, "margin-1") }
        compose.onNodeWithText("Delete Margin").performScrollTo().performClick()
        compose.onNodeWithText("Delete").performClick()
        compose.onNodeWithText("Undo").performClick()
        compose.waitForIdle()
        assertTrue(services.margins.all.value.any { it.id == "margin-1" })
    }

    @Test fun exportingAVoiceMarginAsksAndTextOnlySharesTheNoteAlone() {
        val notes = object : NotesRepository by NotesRepository.Unavailable {
            override suspend fun exportMargin(marginId: String) = listOf(
                WrittenFile("/a.m4a", "audio/mp4", uri = "content://x/a.m4a"), WrittenFile("/a.md", "text/markdown", uri = "content://x/a.md"))
        }
        val withNotes = object : Services by services { override val notes = notes }
        show { MarginScreen(withNotes, navigator, "margin-1") }
        compose.onNodeWithText("Export this Margin").performScrollTo().performClick()
        compose.onNodeWithText("Text only").performClick()
        compose.waitForIdle()
        val sent = shadowOf(ApplicationProvider.getApplicationContext<Application>()).nextStartedActivity
            .getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)!!
        assertEquals(Intent.ACTION_SEND, sent.action)
        assertEquals("content://x/a.md", sent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java).toString())
        assertTrue(sent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
    }

    @Test fun anExportThatFailsSaysWhy() {
        show { MarginScreen(services, navigator, "margin-1") }
        compose.onNodeWithText("Export this Margin").performScrollTo().performClick()
        compose.onNodeWithText("Notes and exports aren't available here.").assertExists()
    }

    @Test fun aStoreThatRefusesSaysSoInsteadOfCrashing() {
        val refusing = object : MarginsRepository by services.margins {
            override suspend fun delete(id: String) = error("not_yours")
            override suspend fun setStarred(id: String, starred: Boolean) = error("disk full")
        }
        val wired = object : Services by services { override val margins = refusing }
        show { MarginScreen(wired, navigator, "margin-2") }
        compose.onNodeWithText("Hide this Margin").performScrollTo().performClick()
        compose.onNodeWithText("Hide").performClick()
        compose.waitForIdle()
        compose.onNodeWithText("That didn't work. Nothing was changed.").assertExists()
        compose.onNodeWithText("Margin deleted.").assertDoesNotExist()
    }

    @Test fun replyingFromAFriendsMarginOpensCaptureForIt() {
        show { MarginScreen(services, navigator, "margin-2") }
        compose.onNodeWithText("Reply in writing").performScrollTo().performClick()
        compose.onNodeWithText("Delete Margin").assertDoesNotExist()
        assertEquals(listOf("capture:true:margin-2"), navigator.calls)
    }
}

class ListenBackSessionTest {
    private val services = FakeServices()
    private val store = MemoryHistory()
    private val player = EpisodePlayer()
    private var made = 0
    private val file = java.io.File.createTempFile("week", ".wav").apply { deleteOnExit() }
    private val session = ListenBackSession(player, store, CoroutineScope(Dispatchers.Unconfined), { ids ->
        made++
        RenderedEpisode(file.path, ids.mapIndexed { i, id -> Chapter("lb-$id", "", startMs = 3_000L + i * 20_000) }, ids, 43_000)
    }) { Instant.parse("2026-12-24T12:00:00Z") }
    private val ids = listOf("margin-1", "margin-3")

    private fun playTo(ms: Long) {
        var at = player.state.value.positionMs
        while (at < ms) { at = minOf(at + 1_000, ms); player.state.value = player.state.value.copy(positionMs = at) }
    }

    @Test fun whatIsHeardThroughIsPassedAndKeepIsRemembered() {
        session.open(ids, "s")
        assertEquals(file.path, player.path)
        session.toggleKeep()
        playTo(24_000)
        assertEquals(1, store.history.position)
        assertEquals(setOf("margin-1"), store.history.passed.keys)
        playTo(43_000)
        assertTrue(session.state.value.ended)
        assertFalse(player.state.value.playing)
        assertEquals(setOf("margin-1"), store.history.kept.keys)
        assertEquals(setOf("margin-1", "margin-3"), store.history.passed.keys)
    }

    @Test fun aDragPastAMarginLetsNothingGo() {
        session.open(ids, "s")
        player.seekTo(30_000)
        assertEquals(1, store.history.position)
        assertTrue(store.history.passed.isEmpty())
    }

    @Test fun leavingTheScreenKeepsPlayingAndTheSameWeekIsNotMadeTwice() {
        session.open(ids, "s")
        playTo(10_000)
        session.close()
        assertTrue(player.state.value.playing)
        session.pause()
        session.open(ids, "s")
        assertEquals(1, made)
        assertTrue(player.state.value.playing)
        assertEquals(10_000L, player.state.value.positionMs)
        session.open(ids, "edited")
        assertEquals(2, made)
    }

    @Test fun nextSkipsToTheNextChapterAndSomethingElsePlayingEndsTheWatch() {
        session.open(ids, "s")
        session.next()
        assertEquals(23_000L, player.state.value.positionMs)
        assertEquals(setOf("margin-1"), store.history.passed.keys)
        player.state.value = player.state.value.copy(itemId = "item-article", positionMs = 40_000)
        assertFalse(session.state.value.playing)
        assertEquals(1, store.history.position)
    }
}

/** The fake player with an episode that really loads. */
internal class EpisodePlayer(private val base: FakePlayer = FakePlayer()) : PlayerController by base {
    override val state = base.state
    var path: String? = null
    override suspend fun playEpisode(path: String, title: String, chapters: List<Chapter>, at: Long) {
        this.path = path
        state.value = state.value.copy(itemId = PlayerController.EPISODE_ID, playing = true, positionMs = at, durationMs = 43_000)
    }
}
