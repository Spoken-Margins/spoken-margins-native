package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.Serializable

/** Where a Margin sits: a time in a recording, or a UTF-16 range of an item's text. */
@Serializable
data class MarginPlace(val mediaTimeMs: Long? = null, val charStart: Int? = null, val charEnd: Int? = null, val quote: String? = null)

@Serializable
data class Margin(
    val id: String,
    val itemId: String,
    val itemTitle: String = "",
    val place: MarginPlace,
    val createdAt: String,
    val audioPath: String? = null,
    val audioDurationMs: Long? = null,
    /** What the listener wrote, or their recording's words. */
    val text: String? = null,
    val transcribing: Boolean = false,
    val starred: Boolean = false,
    /** Set on a friend's Margin. */
    val senderName: String? = null,
    val layerId: String? = null,
    /** The Margin this one answers. */
    val replyToId: String? = null,
    val heard: Boolean = true,
    /** Recognition ran and got no words; offer Retry. */
    val transcriptFailed: Boolean = false,
    /** A friend's written Margin is read aloud unless the listener or the sender turned that off. */
    val readAloud: Boolean = true,
    /** The source's words around the place, for showing where it was made. */
    val context: String? = null,
    /** A marked spot with no words yet; writing on it with [MarginsRepository.editText] answers it. */
    val mark: Boolean = false,
)

interface MarginsRepository {
    /** The listener's own and friends', newest first. */
    val all: Flow<List<Margin>>

    fun forItem(itemId: String): Flow<List<Margin>>
    suspend fun addWritten(itemId: String, place: MarginPlace, text: String, replyToId: String? = null): Margin

    /** Takes over the file at [audioPath]. Its words arrive later through [all]. */
    suspend fun addSpoken(itemId: String, place: MarginPlace, audioPath: String, replyToId: String? = null): Margin
    suspend fun editText(id: String, text: String)
    suspend fun setStarred(id: String, starred: Boolean)
    suspend fun markHeard(id: String)
    suspend fun delete(id: String)
    suspend fun undoDelete(id: String)

    /** Marks a spot without a sound or a screen. Two presses in a moment are one mark. */
    suspend fun mark(itemId: String, place: MarginPlace) {}

    /** Asks for a spoken Margin's words again. */
    suspend fun retryTranscription(id: String) {}

    /** The listener's choice for a friend's written Margin. */
    suspend fun setReadAloud(id: String, on: Boolean) {}

    /** The Margin's words with fillers and false starts taken out, or null when there is nothing to take out. */
    suspend fun tidyProposal(id: String): String? = null

    /** Shows [text] in place of the words heard, which are kept. Null keeps the original and stops offering. */
    suspend fun useTidy(id: String, text: String?) {}

    /** Reads the Library again, after something else changed Margins (an accepted packet, a moved item). */
    suspend fun refresh() {}
}
