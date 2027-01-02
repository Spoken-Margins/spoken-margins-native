package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.emptyFlow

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
    /** [Unavailable] is the phone's own voice on a phone with no speech engine that reads offline. */
    enum class State { Ready, NotDownloaded, Downloading, Failed, Unavailable }
}

/** A stretch of narration: mono 16-bit PCM for UTF-16 [charStart] until [charEnd] of the item's text. */
class NarrationChunk(
    val charStart: Int,
    val charEnd: Int,
    val sampleRate: Int,
    val pcm: ShortArray,
    /** Set on a footnote read where it is cited, and on the tone that stands in for it. */
    val footnote: Footnote? = null,
    /** Set when another voice than the chosen one made this: why, to say while it is heard. */
    val standIn: String? = null,
)

/**
 * [cue] is the tone of "Chime where cited": the player can offer "Hear note" ([NarrationEngine.narrateNote]).
 * When a chunk that [ends] a note has played to its end, the player reports [NarrationEngine.noteHeard].
 */
data class Footnote(val label: String, val cue: Boolean = false, val ends: Boolean = false)

/** Where a listener hears an article's footnotes, stored as the iPhone app stores it. */
enum class FootnoteMode(val stored: String, val title: String) {
    WhereCited("whereCited", "Read where cited"),
    Chime("chime", "Chime where cited"),
    AtEnd("atEnd", "Read at the end"),
}

private val noFootnoteChoice: StateFlow<FootnoteMode> = MutableStateFlow(FootnoteMode.WhereCited)
private val noNotice: StateFlow<String?> = MutableStateFlow(null)

interface NarrationEngine {
    val voices: StateFlow<List<Voice>>
    val selected: StateFlow<Voice?>

    /** Why a voice other than the chosen one is reading, or a download was refused. To show the listener. */
    val notice: StateFlow<String?> get() = noNotice

    val footnoteMode: StateFlow<FootnoteMode> get() = noFootnoteChoice
    fun setFootnoteMode(mode: FootnoteMode) {}

    /**
     * Gets the chosen voice ready in the background, so the first Play doesn't wait for it. For a screen that can play
     * text, when it opens. Does nothing once the voice is ready.
     */
    fun warmUp() {}

    /** The note cited where [note] is, read on its own. */
    fun narrateNote(text: String, note: String, voiceId: String? = null): Flow<NarrationChunk> = emptyFlow()

    /** A note was heard to its end, so the notes chapter passes over it until the app is closed. */
    fun noteHeard(text: String, note: String) {}

    /**
     * Renders the whole item now and keeps it, so [narrate] with the same [itemId] and voice starts at once.
     * Emits 0 to 1. Cancelling keeps what is done, and calling again carries on from there.
     */
    fun prepare(itemId: String, text: String, voiceId: String? = null): Flow<Float> = emptyFlow()
    suspend fun removePrepared(itemId: String) {}
    suspend fun preparedBytes(itemId: String): Long = 0

    suspend fun select(voiceId: String)
    suspend fun download(voiceId: String)
    suspend fun remove(voiceId: String)

    /**
     * Renders on the phone, in order, from [charStart]. The collector sets the pace; cancelling stops the work.
     * [text] is the item's text; with its [itemId], a PDF is read without tables, references and running heads.
     */
    fun narrate(text: String, charStart: Int = 0, voiceId: String? = null, itemId: String? = null): Flow<NarrationChunk>
}
