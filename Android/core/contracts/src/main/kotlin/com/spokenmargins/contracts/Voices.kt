package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

data class Voice(
    /** As the iPhone app names it: "kitten:jasper", "supertonic:M2", "system". */
    val id: String,
    val name: String,
    val engine: Engine,
    val state: State = State.Ready,
    val downloadBytes: Long = 0,
    /** 0 to 1 while [State.Downloading]. */
    val progress: Float? = null,
) {
    enum class Engine { Kitten, Supertonic, Kokoro, System }
    enum class State { Ready, NotDownloaded, Downloading, Failed }
}

/** A stretch of narration: mono 16-bit PCM for UTF-16 [charStart] until [charEnd] of the item's text. */
class NarrationChunk(val charStart: Int, val charEnd: Int, val sampleRate: Int, val pcm: ShortArray)

private val noNotice: StateFlow<String?> = MutableStateFlow(null)

interface NarrationEngine {
    val voices: StateFlow<List<Voice>>
    val selected: StateFlow<Voice?>

    /** Why a voice other than the chosen one is reading, or a download was refused. To show the listener. */
    val notice: StateFlow<String?> get() = noNotice

    suspend fun select(voiceId: String)
    suspend fun download(voiceId: String)
    suspend fun remove(voiceId: String)

    /** Renders on the phone, in order, from [charStart]. The collector sets the pace; cancelling stops the work. */
    fun narrate(text: String, charStart: Int = 0, voiceId: String? = null): Flow<NarrationChunk>
}
