package com.spokenmargins.recording

import android.content.Context
import com.spokenmargins.contracts.EndPhraseHint
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginDraft
import com.spokenmargins.contracts.MarginsRepository
import com.spokenmargins.contracts.PlayerController
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.MicHealth
import com.spokenmargins.contracts.StopReason
import com.spokenmargins.contracts.fakes.FakeMargins
import com.spokenmargins.contracts.fakes.FakePlayer
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.io.File
import java.util.concurrent.Executors

/** The recorder with the real Swift rules and real files; the microphone, recognizer and phone are stand-ins. */
@RunWith(RobolectricTestRunner::class)
class AndroidMarginRecorderTest {
    @get:Rule val folder = TemporaryFolder()
    private val frames = M4a.framesFromAdts(File(javaClass.getResource("/tone.aac")!!.toURI()))
    private val margins = FakeMargins()
    private val player = FakePlayer()
    private val cues = mutableListOf<String>()
    private var now = 0L
    private var interrupt: (Interruption) -> Unit = {}
    private var hear: (Heard) -> Unit = {}
    private var microphone = Microphone()
    private val draft = MarginDraft("item-episode", MarginPlace(mediaTimeMs = 882_000))

    private class Microphone {
        var starts = 0
        var frame: (ByteArray) -> Unit = {}
        var running = false
    }

    private lateinit var store: RecordingStore
    private lateinit var recorder: AndroidMarginRecorder
    private val mainThread = Executors.newSingleThreadExecutor { Thread(it, "test-main") }.asCoroutineDispatcher()
    private val playerThreads = mutableListOf<String>()
    private var onScreen = true
    private var gate: CompletableDeferred<Unit>? = null
    private var phraseFails = false

    private fun threaded(player: PlayerController) = object : PlayerController by player {
        private fun note() { playerThreads += Thread.currentThread().name }
        override suspend fun endCapture() { note(); player.endCapture() }
        override fun pause() { note(); player.pause() }
    }

    private fun gated(margins: MarginsRepository) = object : MarginsRepository by margins {
        override suspend fun addSpoken(itemId: String, place: MarginPlace, audioPath: String, replyToId: String?): Margin {
            gate?.await()
            return margins.addSpoken(itemId, place, audioPath, replyToId)
        }
    }

    @After fun tearDown() = mainThread.close()

    @Before fun setUp() {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        java.util.Locale.setDefault(java.util.Locale.US)
        store = RecordingStore(folder.root)
        val context: Context = RuntimeEnvironment.getApplication()
        recorder = AndroidMarginRecorder(
            context, store, { gated(margins) }, { threaded(player) },
            microphone = { _, onFrame ->
                microphone.starts += 1
                microphone.frame = onFrame
                microphone.running = true
                object : AudioInput {
                    override val running get() = microphone.running
                    override fun stop() { microphone.running = false }
                }
            },
            phrases = { _, onHeard, _ ->
                check(!phraseFails) { "no recognizer" }
                hear = onHeard
                object : PhraseListening {
                    override fun write(samples: ShortArray, count: Int) {}
                    override fun close() {}
                }
            },
            interruptions = { on -> interrupt = on; {} },
            cues = { cues += it },
            clock = { now },
            pollMs = 5,
            main = mainThread,
            onScreen = { onScreen },
        )
    }

    private fun speak() = frames.forEach(microphone.frame)

    private suspend fun until(condition: () -> Boolean) = withTimeout(10_000) { while (!condition()) delay(2) }

    @Test fun saveKeepsAnM4aAndTheNoteUntilAMarginNamesIt() = runBlocking {
        recorder.start(draft)
        speak()
        now = 1_100
        val audio = recorder.stop()!!
        assertEquals(M4a.durationMs(frames.size), audio.durationMs)
        assertEquals(frames.size, M4a.read(File(audio.path)).size)
        assertEquals(listOf("saved"), cues)
        // The app dies here, before the Margin is stored: the next launch still knows where it belongs.
        assertEquals(draft, RecordingStore(folder.root).unsaved().single().draft)
        store.saved(audio.path)
        assertEquals(emptyList<Any>(), RecordingStore(folder.root).unsaved())
        assertTrue(File(audio.path).exists())
    }

    @Test fun aKilledRecordingIsMadeIntoAnM4aAtTheNextLaunch() = runBlocking {
        recorder.start(draft)
        speak()
        // Nothing closes the recording: the next launch reads the stream as it was left.
        val recovered = RecordingStore(folder.root).unsaved().single()
        assertEquals(frames.size, M4a.read(File(recovered.path)).size)
        assertEquals(draft, recovered.draft)
    }

    @Test fun aChoiceMadeWhileRecordingIsWhatRecoveryReads() = runBlocking {
        recorder.start(draft.copy(replyToId = "shared::layer::friend"))
        speak()
        recorder.updateDraft(draft)
        assertEquals(draft, RecordingStore(folder.root).unsaved().single().draft)
    }

    @Test fun thePlayerIsOnlyCalledOnTheMainThread() = runBlocking {
        recorder.start(MarginDraft("item-episode", player.beginCapture()))
        speak()
        now = 2_000
        interrupt(Interruption.HeadphonesRemoved)
        until { playerThreads.size == 2 }
        assertEquals(emptyList<String>(), playerThreads.filterNot { it.startsWith("test-main") })
    }

    @Test fun finishSavesAHeadphoneMarginAndCarriesOn() = runBlocking {
        recorder.start(MarginDraft("item-episode", player.beginCapture()))
        speak()
        now = 2_000
        recorder.finish()
        assertFalse(recorder.state.value.recording)
        assertNotNull(recorder.state.value.savedMarginId)
        assertNull(recorder.state.value.stopRequested)
        assertTrue(player.state.value.playing)
    }

    @Test fun theStateStaysRecordingUntilTheMarginIsStored() = runBlocking {
        gate = CompletableDeferred()
        recorder.start(draft)
        speak()
        now = 2_000
        interrupt(Interruption.HeadphonesRemoved)
        until { !microphone.running }
        delay(100)
        assertTrue(recorder.state.value.recording)
        gate!!.complete(Unit)
        until { !recorder.state.value.recording }
        assertNotNull(recorder.state.value.savedMarginId)
    }

    @Test fun offScreenNothingStarts() = runBlocking {
        onScreen = false
        assertTrue(runCatching { recorder.start(draft) }.isFailure)
        assertEquals(0, microphone.starts)
        assertFalse(recorder.state.value.recording)
    }

    @Test fun aStartThatFailsHalfWayLetsTheMicrophoneGo() = runBlocking {
        phraseFails = true
        assertTrue(runCatching { recorder.start(draft) }.isFailure)
        assertFalse(microphone.running)
        assertFalse(recorder.state.value.recording)
        assertEquals(emptyList<Any>(), RecordingStore(folder.root).unsaved())
    }

    @Test fun aDiscardedFileDoesNotComeBack() = runBlocking {
        recorder.start(draft)
        speak()
        now = 1_100
        val audio = recorder.stop()!!
        recorder.discard(audio.path)
        assertFalse(File(audio.path).exists())
        assertEquals(emptyList<Any>(), RecordingStore(folder.root).unsaved())
    }

    @Test fun discardByPathLeavesASavedMarginsFile() = runBlocking {
        recorder.start(draft)
        speak()
        now = 1_100
        val audio = recorder.stop()!!
        store.saved(audio.path)
        recorder.discard(audio.path)
        assertTrue(File(audio.path).exists())
    }

    @Test fun aRecordingThatHeardNothingSavesNothing() = runBlocking {
        recorder.start(draft)
        now = 1_800
        assertNull(recorder.stop())
        assertEquals(listOf("empty_discarded"), cues)
        assertEquals(emptyList<Any>(), RecordingStore(folder.root).unsaved())
    }

    @Test fun aDeadMicrophoneIsRestartedThenSaidSo() = runBlocking {
        recorder.start(draft)
        now = 2_100
        until { microphone.starts == 2 }
        now = 4_300
        until { microphone.starts == 3 }
        now = 6_500
        until { recorder.state.value.health == MicHealth.NotCapturing }
        assertEquals(listOf("mic_stopped"), cues.distinct())
        recorder.discard()
    }

    @Test fun silenceNeverEndsAMargin() = runBlocking {
        recorder.start(draft)
        speak()
        now = 600_000
        until { recorder.state.value.elapsedMs == 600_000L }
        delay(50)
        assertNull(recorder.state.value.stopRequested)
        assertTrue(recorder.state.value.recording)
        recorder.discard()
    }

    @Test fun stopMarginSavesAndCarriesOn() = runBlocking {
        player.resume()
        val place = player.beginCapture()
        recorder.start(MarginDraft("item-episode", place))
        assertEquals(EndPhraseHint.Listening, recorder.state.value.endPhrase)
        speak()
        now = 3_000
        hear(Heard("salt was money", emptyList(), isFinal = false))
        now = 6_000
        hear(Heard("salt was money stop margin", emptyList(), isFinal = false))
        until { recorder.state.value.endPhrase == EndPhraseHint.Finishing }
        now = 9_000
        val state = withTimeout(10_000) { recorder.state.first { it.savedMarginId != null } }
        assertEquals(StopReason.Phrase, state.stopRequested)
        val saved = margins.all.value.single { it.id == state.savedMarginId }
        assertEquals(place, saved.place)
        assertTrue(store.endedByPhrase(saved.audioPath!!))
        until { player.state.value.playing }
    }

    @Test fun headphonesComingOutSavesAndLeavesTheSourcePaused() = runBlocking {
        player.resume()
        recorder.start(MarginDraft("item-episode", player.beginCapture()))
        speak()
        now = 2_000
        interrupt(Interruption.HeadphonesRemoved)
        val state = withTimeout(10_000) { recorder.state.first { it.savedMarginId != null } }
        assertNotNull(state.savedMarginId)
        delay(50)
        assertFalse(player.state.value.playing)
    }

    @Test fun aCallSavesAndTheSourceWaitsForItToEnd() = runBlocking {
        player.resume()
        recorder.start(MarginDraft("item-episode", player.beginCapture()))
        speak()
        now = 2_000
        interrupt(Interruption.Call)
        withTimeout(10_000) { recorder.state.first { it.savedMarginId != null } }
        assertFalse(player.state.value.playing)
        interrupt(Interruption.Over)
        until { player.state.value.playing }
    }
}
