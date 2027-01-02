package com.spokenmargins.recording

import android.content.Context
import android.os.Build
import android.os.SystemClock
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.EndPhraseHint
import com.spokenmargins.contracts.MarginDraft
import com.spokenmargins.contracts.MarginRecorder
import com.spokenmargins.contracts.MarginsRepository
import com.spokenmargins.contracts.MicHealth
import com.spokenmargins.contracts.PlayerController
import com.spokenmargins.contracts.RecordedAudio
import com.spokenmargins.contracts.RecorderState
import com.spokenmargins.contracts.StopReason
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import java.util.Locale
import kotlin.math.abs

/** The live recognizer listening for "stop margin" beside a recording. */
interface PhraseListening {
    fun write(samples: ShortArray, count: Int)
    fun close()
}

fun interface PhraseListener {
    /** Null when this phone can't listen. */
    fun listen(language: String, onHeard: (Heard) -> Unit, onEnd: () -> Unit): PhraseListening?
}

class OnDevicePhraseListener(private val context: Context) : PhraseListener {
    override fun listen(language: String, onHeard: (Heard) -> Unit, onEnd: () -> Unit): PhraseListening? {
        if (Build.VERSION.SDK_INT < 33 || !OnDevice.available(context)) return null
        val recognition = Recognition(context, language, onHeard, onEnd = { onEnd() })
        // A recognizer that can't start only costs "stop margin", never the recording.
        runCatching { recognition.start() }.getOrElse { return null }
        return object : PhraseListening {
            override fun write(samples: ShortArray, count: Int) = recognition.write(OnDevice.downsample(samples, count))
            override fun close() = recognition.cancel()
        }
    }
}

/**
 * Records a spoken Margin. Silence never ends one (#3650): the listener's Save, "stop margin", or something that takes
 * the microphone away does.
 */
class AndroidMarginRecorder(
    private val context: Context,
    private val store: RecordingStore,
    private val margins: () -> MarginsRepository,
    private val player: () -> PlayerController,
    private val microphone: AudioInput.Factory = MicrophoneInput,
    private val phrases: PhraseListener = OnDevicePhraseListener(context),
    private val interruptions: Interruptions = PhoneInterruptions(context),
    private val cues: Cues = PhoneCues(context),
    private val clock: () -> Long = SystemClock::elapsedRealtime,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
    private val pollMs: Long = 250,
    /** The listener's choice to end a Margin by saying so. */
    private val endsByPhrase: suspend () -> Boolean = { true },
    /** The player belongs to the main thread; everything else here runs off it. */
    private val main: CoroutineDispatcher = Dispatchers.Main.immediate,
    /** Android only lets an app that is on screen start using the microphone. */
    private val onScreen: () -> Boolean = ::appIsOnScreen,
) : MarginRecorder {
    private val mutable = MutableStateFlow(RecorderState())
    override val state: StateFlow<RecorderState> = mutable.asStateFlow()

    private class Capture(@Volatile var draft: MarginDraft?, var take: RecordingStore.Take) {
        var input: AudioInput? = null
        var startedAtMs = 0L
        @Volatile var phrase: PhraseListening? = null
        var phraseStartedAtMs = 0L
        val words = HeardWords()
        /** Results with when they arrived, taken one at a time: two out of order would mix up the last words. */
        val results = Channel<Pair<Heard, Long>>(Channel.UNLIMITED)
        var unwatch: () -> Unit = {}
        var poll: Job? = null
    }

    private val lock = Mutex()
    private var capture: Capture? = null

    /** The newest capture from the moment it has a file, so a choice made while the microphone opens isn't lost. */
    @Volatile private var newest: Capture? = null

    /** Set after a call ended a Margin: lets the source go on once the call is over. */
    private var resumeAfterCall: (suspend () -> Unit)? = null

    override suspend fun start() = begin(null)
    override suspend fun start(draft: MarginDraft) = begin(draft)

    private suspend fun begin(draft: MarginDraft?) = lock.withLock {
        if (capture != null) return@withLock
        // Said before anything starts: a service or microphone Android refuses would otherwise crash or record nothing.
        check(onScreen()) { "Open Spoken Margins to record." }
        resumeAfterCall?.invoke()
        val session = Capture(draft, store.begin(draft))
        newest = session
        mutable.value = RecorderState(recording = true, health = MicHealth.Starting)
        try {
            // The microphone first: a service started for a microphone that then fails has nothing to show.
            session.input = open(session)
            RecordingService.start(context)
        } catch (error: Exception) {
            session.take.discard()
            RecordingService.stop(context)
            mutable.value = RecorderState()
            cues.play("could_not_start")
            throw error
        }
        session.startedAtMs = clock()
        try {
            SwiftCore.call<At, JsonElement>("margins.capture.begin", At(session.startedAtMs))
            capture = session
            session.unwatch = interruptions.watch { event -> scope.launch { interrupted(event) } }
            listen(session)
        } catch (error: Throwable) {
            // Cancelled or failed half way: no screen will stop this microphone.
            release(session)
            session.take.discard()
            mutable.value = RecorderState()
            throw error
        }
        session.poll = scope.launch {
            while (isActive) {
                delay(pollMs)
                poll(session)
            }
        }
    }

    override fun updateDraft(draft: MarginDraft) {
        val session = newest ?: return
        session.draft = draft
        session.take.update(draft)
    }

    private fun open(session: Capture): AudioInput {
        val take = session.take
        return microphone.start(
            { samples, count ->
                var peak = 0
                for (index in 0 until count) peak = maxOf(peak, abs(samples[index].toInt()))
                mutable.update { it.copy(level = (peak / 32_767f).coerceIn(0f, 1f)) }
                session.phrase?.write(samples, count)
            },
            take::add,
        )
    }

    private suspend fun listen(session: Capture) {
        val language = Locale.getDefault()
        val on: Boolean = SwiftCore.call(
            "margins.phrase.begin", PhraseStart(endsByPhrase(), true, language.language, thermalIsSerious(context)))
        if (!on) return
        session.phraseStartedAtMs = clock()
        scope.launch { for ((heard, atMs) in session.results) heard(session, heard, atMs) }
        session.phrase = phrases.listen(
            language.toLanguageTag(),
            { heard -> session.results.trySend(heard to clock()) },
            { mutable.update { it.copy(endPhrase = EndPhraseHint.None) } },
        )
        if (session.phrase != null) mutable.update { it.copy(endPhrase = EndPhraseHint.Listening) }
    }

    private suspend fun heard(session: Capture, heard: Heard, atMs: Long) {
        val step = lock.withLock {
            if (capture !== session) return
            val since = atMs - session.phraseStartedAtMs
            val from = session.words.guessStartMs
            val said = session.words.take(heard, since).map { Word(it.text, it.startMs, it.endMs) }
            SwiftCore.call<Hear, String>("margins.phrase.hear", Hear(said, heard.isFinal, since, said.firstOrNull()?.startMs ?: from))
        }
        follow(step)
    }

    private fun follow(step: String) {
        when (step) {
            "finishing" -> mutable.update { it.copy(endPhrase = EndPhraseHint.Finishing) }
            "listening" -> mutable.update { it.copy(endPhrase = EndPhraseHint.Listening) }
            // On a coroutine of its own: ending cancels the poll, which may be the one asking.
            "end" -> scope.launch { end(StopReason.Phrase) }
        }
    }

    private suspend fun poll(session: Capture) {
        var step = "unchanged"
        lock.withLock {
            if (capture !== session || mutable.value.stopRequested != null) return
            val now = clock()
            val captured = M4a.durationMs(session.take.frames)
            val observed: Observed = SwiftCore.call(
                "margins.capture.observe", Observe(now, session.input?.running == true, captured))
            val health = when (observed.health) {
                "capturing" -> MicHealth.Capturing
                "notCapturing" -> MicHealth.NotCapturing
                else -> MicHealth.Starting
            }
            if (health == MicHealth.NotCapturing && mutable.value.health != MicHealth.NotCapturing) cues.play("mic_stopped")
            mutable.update { it.copy(elapsedMs = now - session.startedAtMs, health = health) }
            if (observed.restart) restart(session)
            if (session.phrase != null) {
                step = SwiftCore.call(
                    "margins.phrase.hear", Hear(emptyList(), false, now - session.phraseStartedAtMs, null))
            }
        }
        follow(step)
    }

    /** A new recording in place of one that never took in any audio. Called with [lock] held. */
    private suspend fun restart(session: Capture) {
        session.input?.stop()
        session.input = null
        session.take.discard()
        session.take = store.begin(session.draft)
        try {
            session.input = open(session)
            SwiftCore.call<At, JsonElement>("margins.capture.restarted", At(clock()))
        } catch (_: Exception) {
            SwiftCore.call<JsonElement>("margins.capture.restartFailed")
            mutable.update { it.copy(health = MicHealth.NotCapturing) }
        }
    }

    override suspend fun retryMicrophone() {
        lock.withLock {
            val session = capture ?: return
            if (SwiftCore.call<At, Boolean>("margins.capture.retry", At(clock()))) restart(session)
        }
    }

    override suspend fun stop(): RecordedAudio? = lock.withLock {
        val session = capture ?: return@withLock null
        // A call or lost headphones may already have closed the microphone of a recording with no draft.
        val cut = mutable.value.stopRequested.let { it != null && it != StopReason.Phrase }
        finish(session, byPhrase = mutable.value.stopRequested == StopReason.Phrase, interrupted = cut)
            .also { mutable.value = RecorderState() }
    }

    override suspend fun finish() = end(null)

    override suspend fun discard(path: String) = withContext(Dispatchers.IO) { store.discardUnsaved(path) }

    /** Closes the recording. Called with [lock] held. */
    private suspend fun finish(session: Capture, byPhrase: Boolean, interrupted: Boolean): RecordedAudio? {
        val running = session.input?.running == true
        release(session)
        val captured = M4a.durationMs(session.take.frames)
        val verdict: String = SwiftCore.call("margins.capture.verdict", Verdict(clock(), captured, running, interrupted))
        val file = if (verdict == "discard_empty") {
            session.take.discard()
            null
        } else {
            withContext(Dispatchers.IO) { session.take.finish(byPhrase) }
        }
        cues.play(
            when {
                file == null -> "empty_discarded"
                verdict == "save_cut_short" -> "saved_maybe_cut"
                else -> "saved"
            })
        return file?.let { RecordedAudio(it.path, captured) }
    }

    private fun release(session: Capture) {
        capture = null
        session.poll?.cancel()
        session.unwatch()
        session.phrase?.close()
        session.phrase = null
        session.results.close()
        session.input?.stop()
        session.input = null
        RecordingService.stop(context)
    }

    override suspend fun discard() {
        lock.withLock {
            val session = capture ?: return
            release(session)
            session.take.discard()
            mutable.value = RecorderState()
        }
    }

    private suspend fun interrupted(event: Interruption) {
        when (event) {
            Interruption.Over -> lock.withLock { resumeAfterCall?.invoke() }
            Interruption.HeadphonesRemoved -> end(StopReason.HeadphonesRemoved)
            Interruption.Call -> end(StopReason.Interrupted, call = true)
            Interruption.TakenOver -> end(StopReason.Interrupted)
        }
    }

    /**
     * Something other than the screen ended the capture; [reason] is null when it was a second press on the
     * headphones. With a draft the Margin is saved here, since the screen may be off. Without one the screen is asked
     * to stop.
     */
    private suspend fun end(reason: StopReason?, call: Boolean = false) {
        lock.withLock {
            val session = capture ?: return
            if (mutable.value.stopRequested != null) return
            val draft = session.draft
            val cut = reason != null && reason != StopReason.Phrase
            if (draft == null) {
                if (cut) {
                    session.input?.stop()
                    session.input = null
                }
                mutable.update { it.copy(stopRequested = reason, endPhrase = EndPhraseHint.None) }
                return
            }
            // A call's end arrives on the same watch, so it is kept until then.
            val unwatchLater = session.unwatch.takeIf { call }
            if (call) session.unwatch = {}
            // The state stays "recording" until the Margin is stored, so no watcher takes the gap for a failure.
            // If either step fails the recording and its note stay, and the next launch saves it.
            val saved = runCatching {
                finish(session, reason == StopReason.Phrase, interrupted = cut)?.let {
                    margins().addSpoken(draft.itemId, draft.place, it.path, draft.replyToId)
                }
            }.getOrNull()
            mutable.value = RecorderState(stopRequested = reason, savedMarginId = saved?.id)
            when {
                !cut -> onPlayer { endCapture() }
                unwatchLater != null -> resumeAfterCall = {
                    resumeAfterCall = null
                    unwatchLater()
                    onPlayer { endCapture() }
                }
                // Headphones came out or another app took over: the source must not start on the speaker.
                else -> onPlayer {
                    endCapture()
                    pause()
                }
            }
        }
    }

    private suspend fun onPlayer(act: suspend PlayerController.() -> Unit) = withContext(main) { player().act() }

    @Serializable private data class At(val nowMs: Long)
    @Serializable private data class Observe(val nowMs: Long, val running: Boolean, val capturedMs: Long)
    @Serializable private data class Observed(val health: String, val restart: Boolean)
    @Serializable private data class Verdict(val nowMs: Long, val capturedMs: Long, val running: Boolean, val interrupted: Boolean)
    @Serializable private data class PhraseStart(
        val switchedOn: Boolean, val speechAvailable: Boolean, val languageCode: String, val thermalSerious: Boolean)
    @Serializable private data class Word(val text: String, val startMs: Long, val endMs: Long)
    @Serializable private data class Hear(val words: List<Word>, val isFinal: Boolean, val sinceStartMs: Long, val resultStartMs: Long?)
}
