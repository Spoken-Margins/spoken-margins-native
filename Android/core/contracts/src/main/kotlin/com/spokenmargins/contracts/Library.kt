package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.Serializable

/** Narrated text (articles, PDFs, books) or a recording (podcasts, audio files). Swift's `mediaType`. */
enum class ItemKind { Text, Audio }

@Serializable
data class LibraryItem(
    val id: String,
    val title: String,
    val mediaType: String,
    val status: String = "ready",
    val author: String? = null,
    val sourceTitle: String? = null,
    val sourceURL: String? = null,
    /** ISO 8601, as every date that crosses the bridge. */
    val createdAt: String? = null,
    val publishedAt: String? = null,
    val mediaURL: String? = null,
    val artworkURL: String? = null,
    val durationMs: Long? = null,
    val textCharacterCount: Int? = null,
    val finished: Boolean = false,
    /** How far the listener is, 0 to 1; null when they haven't started. */
    val progress: Float? = null,
    val marginCount: Int = 0,
    val downloaded: Boolean = false,
) {
    val kind: ItemKind get() = if (mediaType in setOf("text", "pdf")) ItemKind.Text else ItemKind.Audio
}

@Serializable
data class ItemCollection(val id: String, val name: String, val itemIds: List<String> = emptyList())

/** One paragraph, heading or figure of a text item. Offsets are UTF-16, the same as Kotlin's and the packets'. */
@Serializable
data class TextBlock(val start: Int, val end: Int, val kind: Kind = Kind.Paragraph, val level: Int = 0, val imageURL: String? = null) {
    @Serializable
    enum class Kind { Heading, Paragraph, Quote, ListItem, Code, Figure, Table, Footnote }
}

@Serializable
data class ItemText(val itemId: String, val text: String, val blocks: List<TextBlock> = emptyList())

/** A chapter or a scene of a Listening Map. A text item uses [charStart]; a recording uses [startMs]. */
@Serializable
data class Chapter(val id: String, val title: String, val summary: String? = null, val startMs: Long? = null, val charStart: Int? = null)

@Serializable
data class TranscriptLine(val startMs: Long, val endMs: Long, val text: String, val speaker: String? = null)

interface LibraryRepository {
    val items: Flow<List<LibraryItem>>
    val collections: Flow<List<ItemCollection>>
    val trash: Flow<List<LibraryItem>>

    fun item(id: String): Flow<LibraryItem?>
    suspend fun text(itemId: String): ItemText?

    /** A recording's timed words, when it has a transcript. */
    suspend fun transcript(itemId: String): List<TranscriptLine>
    suspend fun chapters(itemId: String): List<Chapter>
    suspend fun search(query: String): List<LibraryItem>
    suspend fun setFinished(itemId: String, finished: Boolean)
    suspend fun moveToTrash(itemIds: List<String>)
    suspend fun restore(itemIds: List<String>)
    suspend fun deleteForever(itemIds: List<String>)
    suspend fun saveCollection(id: String?, name: String, itemIds: List<String>): ItemCollection
    suspend fun deleteCollection(id: String)
    suspend fun download(itemId: String)
    suspend fun removeDownload(itemId: String)
}
