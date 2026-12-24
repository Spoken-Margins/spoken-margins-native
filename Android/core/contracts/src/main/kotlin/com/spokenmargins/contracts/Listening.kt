package com.spokenmargins.contracts

import kotlinx.coroutines.flow.StateFlow

/** What is loaded and where it is. For a recording [positionMs] is its clock; for text it is the narration's clock. */
data class PlayerState(
    val itemId: String? = null,
    val title: String = "",
    val subtitle: String = "",
    val artworkURL: String? = null,
    val kind: ItemKind = ItemKind.Audio,
    val playing: Boolean = false,
    val buffering: Boolean = false,
    val positionMs: Long = 0,
    /** 0 while unknown. A narrated item's length is an estimate until all of it is rendered. */
    val durationMs: Long = 0,
    /** The UTF-16 range being spoken, for text items. */
    val spokenStart: Int? = null,
    val spokenEnd: Int? = null,
    val speed: Float = 1f,
    /** Set while a Margin plays over the paused source. */
    val playingMarginId: String? = null,
    val sleepTimerEndsAtMs: Long? = null,
    val sleepsAtEndOfChapter: Boolean = false,
    val queue: List<String> = emptyList(),
    val error: String? = null,
)

/** The one playback engine. Screens, the notification, headphones and Android Auto all go through it. */
interface PlayerController {
    val state: StateFlow<PlayerState>

    suspend fun play(itemId: String, at: MarginPlace? = null)
    fun resume()
    fun pause()
    fun seekTo(positionMs: Long)
    fun seekToChar(charStart: Int)
    fun skip(deltaMs: Long)
    fun nextChapter()
    fun previousChapter()
    fun setSpeed(speed: Float)

    /** Pauses the source, plays the Margin, then carries on from where the source was. */
    fun playMargin(marginId: String)
    fun stopMargin()

    /**
     * Plays these Margins of one item in order, each after its short lead-in, then carries on from the saved place
     * ([thenContinue]) or pauses.
     */
    suspend fun reviewMargins(itemId: String, marginIds: List<String>, thenContinue: Boolean) {
        play(itemId)
        marginIds.firstOrNull()?.let(::playMargin)
    }

    /** Carries on from the saved place without stopping for these Margins; they stay unheard. */
    suspend fun playWithout(itemId: String, marginIds: List<String>) = play(itemId)

    /** Pauses for a recording and says where the listener was. [endCapture] resumes only if the source was playing. */
    suspend fun beginCapture(): MarginPlace
    suspend fun endCapture()
    fun setQueue(itemIds: List<String>)
    fun setSleepTimer(minutes: Int?)
    fun sleepAtEndOfChapter()
}
