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
    /** Set while the sleep timer waits for the item to end. [sleepTimerEndsAtMs] is null for both "end of" timers. */
    val sleepsAtEndOfItem: Boolean = false,
    /** Whether to show the Mix with Other Audio control: the listener turned it on in Settings. */
    val mixOffered: Boolean = false,
    /** Other apps keep playing. It lasts until another item is loaded, and nothing turns it on by itself. */
    val mixing: Boolean = false,
    val loweringOtherAudio: Boolean = false,
    /** The voice's level while mixing, 0 to 1. */
    val voiceLevel: Float = 1f,
    /** The ids lined up after the current item, in order. */
    val queue: List<String> = emptyList(),
    val error: String? = null,
    /** A written Margin of the listener's own that playback has just reached; its words are shown, not spoken. */
    val arrivedMarginId: String? = null,
    /** "Chime where cited" only: the footnote the tone just stood in for, or the one being read because it was asked for. */
    val footnote: FootnoteOffer? = null,
    /** A sentence to show once, such as "Stopped at the end of the episode." */
    val notice: String? = null,
)

/** [reading] is false while "Hear note" is offered, and true while "Stop note" is. */
data class FootnoteOffer(val label: String, val reading: Boolean = false)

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

    /** As [endCapture] when nothing was saved: the source carries on from the exact place, with no step back. */
    suspend fun cancelCapture() = endCapture()
    fun setQueue(itemIds: List<String>)
    fun setSleepTimer(minutes: Int?)

    fun sleepAtEndOfChapter()
    fun sleepAtEndOfItem() {}
    fun extendSleepTimer() {}
    fun dismissNotice() {}

    /** Ends the session: stops, unloads the item and drops the notification. Its place is kept. */
    fun close() {}

    /** Back or Forward by the listener's own length: seconds in a recording, a sentence, paragraph or section in text. */
    fun skipForward() = skip(15_000)
    fun skipBack() = skip(-15_000)

    fun setMix(on: Boolean) {}
    fun setLowerOtherAudio(on: Boolean) {}
    fun setVoiceLevel(level: Float) {}

    /**
     * Plays a finished audio file that isn't a Library item, such as Listen Back's, through the same controls.
     * [PlayerState.itemId] is [EPISODE_ID] and no place is kept for it.
     */
    suspend fun playEpisode(path: String, title: String, chapters: List<Chapter>, at: Long = 0) {}

    /** Reads the offered footnote, then goes on from where the source was. */
    fun hearNote() {}
    fun stopNote() {}

    /** The file on this phone for a recording, or null when it isn't here. */
    suspend fun localAudio(itemId: String): String? = null

    companion object {
        const val EPISODE_ID = "listen-back"
    }
}

/**
 * Saves a place to come back to, with one press and no words: the iPhone's silent mark (#6854). It changes nothing
 * about what is playing.
 */
fun interface PlaceMarker {
    suspend fun mark(itemId: String, place: MarginPlace)
}
