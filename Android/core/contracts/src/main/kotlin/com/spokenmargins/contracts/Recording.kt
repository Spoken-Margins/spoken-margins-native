package com.spokenmargins.contracts

import kotlinx.coroutines.flow.StateFlow

data class RecorderState(val recording: Boolean = false, val elapsedMs: Long = 0, /** 0 to 1. */ val level: Float = 0f)

data class RecordedAudio(val path: String, val durationMs: Long)

interface MarginRecorder {
    val state: StateFlow<RecorderState>

    /** Records AAC in an .m4a file, which every shipped iPhone build imports. The microphone permission is already granted. */
    suspend fun start()
    suspend fun stop(): RecordedAudio?
    suspend fun discard()
}

data class Transcript(val text: String)

interface Transcriber {
    /** False when this phone has no on-device recognition; the Margin then keeps its audio with no words. */
    suspend fun available(): Boolean

    /** On the device only. Null when nothing was recognized. */
    suspend fun transcribe(audioPath: String): Transcript?
}
