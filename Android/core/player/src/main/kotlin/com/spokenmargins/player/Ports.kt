package com.spokenmargins.player

/** What the source is played from. */
sealed interface Source {
    val itemId: String

    /** A file on the phone or a URL to stream. */
    data class Recording(override val itemId: String, val uri: String, val durationMs: Long) : Source

    /** Text narrated on the phone, starting at the UTF-16 [charStart]. */
    data class Narrated(override val itemId: String, val text: String, val charStart: Int) : Source
}

/**
 * [standIn] is why another voice than the [chosen] one is reading, or null when the chosen one is.
 */
data class VoiceNow(val standIn: String?, val chosen: String? = null)

/**
 * The thing that makes the source's sound. It has no opinions: [PlaybackEngine] alone decides when it plays.
 * All calls and callbacks are on the engine's thread.
 */
interface SourceTransport {
    interface Listener {
        fun onEnded()
        fun onError(message: String)

        /** The tone standing in for a footnote began. */
        fun onCue(label: String) {}

        /** Buffering or the duration changed. */
        fun onChanged()
    }

    var listener: Listener?
    val positionMs: Long

    /** 0 while unknown; an estimate for narration still being rendered. */
    val durationMs: Long
    val buffering: Boolean

    /** The UTF-16 range being spoken, for narration. */
    val spoken: IntRange?

    /** Whose voice the narration being heard is in. Null while there is none to hear. */
    val voiceNow: VoiceNow?

    fun load(source: Source, positionMs: Long)

    /** Unloads the source. */
    fun stop()
    fun play()
    fun pause()
    fun seekTo(positionMs: Long)
    fun seekToChar(charStart: Int)

    /** The time on the narration's clock at which [charStart] is read. */
    fun msOfChar(charStart: Int): Long
    fun setSpeed(speed: Float)
    fun setVolume(volume: Float)
    fun release()
}

/** What a Margin sounds like: the chime for a friend's, then their recording or a reading of their words. */
data class MarginSound(val chime: Boolean, val audioPath: String?, val speech: String?)

interface MarginVoice {
    /** Returns when it has been heard to the end; throws when it can't be played. Cancelling stops it. */
    suspend fun play(sound: MarginSound, speed: Float)
    fun pause()
    fun resume()
}

/** A footnote read on its own, for "Hear note". */
interface NoteReader {
    /** The note cited where [label] is, as audio files to play in order. */
    suspend fun render(text: String, label: String): List<String>

    /** It was heard to its end. */
    fun heard(text: String, label: String)
}

/** How the app shares the speaker. */
enum class Share { Alone, Mix, MixAndLower }

/** The soft sound a minute before the sleep timer stops. */
fun interface SleepWarning {
    suspend fun play()
}

/**
 * Settings the player obeys that are not yet in [com.spokenmargins.contracts.AppSettings]. The app maps them from the
 * Settings store when it wires the player.
 */
data class PlayerPreferences(
    /** Show the Mix with Other Audio control. */
    val offerMix: Boolean = false,
    /** What one skip moves by in text: "sentence", "paragraph" or "section". */
    val skipUnit: String = "sentence",
    val doublePressMarks: Boolean = false,
)

/** The phone's audio focus. Losses come back through [PlaybackEngine.onFocusLost] and [PlaybackEngine.onFocusGained]. */
interface AudioFocus {
    /** False when the system refuses, as Android 17 does to a background app with no playback service. */
    fun request(): Boolean
    fun abandon()

    /** Takes effect at once; [request] asks in the new way from then on. */
    fun share(share: Share)
}
