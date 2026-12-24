package com.spokenmargins.contracts

import kotlinx.serialization.Serializable

/** A chapter or a scene, placed by [startMs] in a recording or by [charStart] (UTF-16) in text. */
@Serializable
data class MapChapter(
    val id: String,
    val title: String,
    val summary: String? = null,
    val startMs: Long? = null,
    val charStart: Int? = null,
    /** A scene of a model's or the app's map, not a chapter the publisher or author wrote. */
    val scene: Boolean = false,
)

/** A picture, embed, link or table the import kept, where it sits in the text. */
@Serializable
data class SourceElement(
    val id: String,
    val kind: String,
    val charStart: Int,
    val label: String,
    val altText: String? = null,
    val url: String? = null,
    /** Where a link goes, without "www.". */
    val host: String? = null,
    /** A table's cells, header row first. */
    val rows: List<List<String>>? = null,
)

@Serializable
data class TranscriptLine(val startMs: Long, val endMs: Long, val text: String)

/** What Now Playing and the Timeline draw from the item itself. Margins come from [MarginsRepository]. */
@Serializable
data class ItemOutline(
    val overview: String? = null,
    val chapters: List<MapChapter> = emptyList(),
    val elements: List<SourceElement> = emptyList(),
    val transcript: List<TranscriptLine> = emptyList(),
    val canBuild: Boolean = false,
    val canPaste: Boolean = false,
)

/** What to read out and where to go afterwards. Both destinations are null past the last scene of a text. */
@Serializable
data class SkimPlan(val summary: String, val title: String? = null, val destinationMs: Long? = null, val destinationChar: Int? = null)

/** A pasted map the parser rejected; [message] is what the repair prompt shows the model. */
class MapRejected(message: String) : Exception(message)

interface ListeningMaps {
    suspend fun outline(itemId: String): ItemOutline

    /** Makes the app's own chapters on the phone. A map that is already there stays. */
    suspend fun build(itemId: String): ItemOutline

    /** Throws [MapRejected]. */
    suspend fun paste(itemId: String, response: String): ItemOutline
    suspend fun prompt(itemId: String): String
    suspend fun repairPrompt(itemId: String, response: String, error: String): String

    /** Null when the scene to read has no summary. */
    suspend fun skim(itemId: String, backward: Boolean, positionMs: Long? = null, charStart: Int? = null): SkimPlan?
}
