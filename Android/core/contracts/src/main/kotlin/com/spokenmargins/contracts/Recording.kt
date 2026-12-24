package com.spokenmargins.contracts

import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.Serializable

/** Whether audio is really arriving. Say "Recording" only when [Capturing]. */
enum class MicHealth { Starting, Capturing, NotCapturing }

/** What the recording screen's hint line says about "stop margin". */
enum class EndPhraseHint { None, Listening, Finishing }

/** Why a recording asks to be ended. */
enum class StopReason { Phrase, Interrupted, HeadphonesRemoved }

data class RecorderState(
    val recording: Boolean = false,
    val elapsedMs: Long = 0,
    /** 0 to 1. */
    val level: Float = 0f,
    val health: MicHealth = MicHealth.Capturing,
    val endPhrase: EndPhraseHint = EndPhraseHint.None,
    /** Set when something other than the screen ended the capture. A recording started with a [MarginDraft] saves itself. */
    val stopRequested: StopReason? = null,
    /** The Margin the recorder saved by itself. */
    val savedMarginId: String? = null,
)

/** Where a recording belongs. With it the recorder can save the Margin itself and recover it after the app is killed. */
@Serializable
data class MarginDraft(val itemId: String, val place: MarginPlace, val replyToId: String? = null)

data class RecordedAudio(val path: String, val durationMs: Long)

interface MarginRecorder {
    val state: StateFlow<RecorderState>

    /** Records AAC in an .m4a file, which every shipped iPhone build imports. The microphone permission is already granted. */
    suspend fun start()

    /**
     * Records the Margin for [draft]. "stop margin", a call or removed headphones then save it and resume the source
     * without the screen, which may be off. The listener's Save is still [stop] followed by
     * [MarginsRepository.addSpoken] and [PlayerController.endCapture].
     */
    suspend fun start(draft: MarginDraft) = start()

    /** Changes the draft of the recording in progress, such as turning a reply into a plain Margin. */
    fun updateDraft(draft: MarginDraft) {}

    /** After [MicHealth.NotCapturing], records again. Refused when there is already speech worth keeping. */
    suspend fun retryMicrophone() {}
    suspend fun stop(): RecordedAudio?
    suspend fun discard()

    /**
     * For a recording begun with a [MarginDraft]: stop, save the Margin and carry playback on, as "stop margin" does.
     * A second press on the headphones.
     */
    suspend fun finish() {}

    /** Throws away a recording [stop] returned that never became a Margin. A saved Margin's file is left alone. */
    suspend fun discard(path: String) {}
}

data class TranscriptWord(val text: String, val startMs: Long, val endMs: Long)

data class Transcript(val text: String, val words: List<TranscriptWord> = emptyList(), val locale: String? = null)

/** A recording the app was killed before saving. */
data class UnsavedRecording(val path: String, val draft: MarginDraft)

/** What the Margin store needs from whoever made the recording files. */
interface RecordingFiles {
    fun durationMs(path: String): Long? = null

    /** Cuts the file at [atMs], to take a spoken "stop margin" off its end. */
    suspend fun trim(path: String, atMs: Long) {}
    fun endedByPhrase(path: String): Boolean = false

    /** A Margin names the file now, so it needs no recovery. */
    fun saved(path: String) {}
    suspend fun unsaved(): List<UnsavedRecording> = emptyList()

    object None : RecordingFiles
}

interface Transcriber {
    /** False when this phone has no on-device recognition; the Margin then keeps its audio with no words. */
    suspend fun available(): Boolean

    /** On the device only. Null when nothing was recognized. */
    suspend fun transcribe(audioPath: String): Transcript?
}
