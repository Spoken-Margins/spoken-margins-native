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
}
