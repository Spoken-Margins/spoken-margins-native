package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.SerialName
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
    /** The publisher's own description, set on [LibraryRepository.item] only. */
    val description: String? = null,
    /** The iPhone row's status words, such as "Ready to listen" or "Audio ready". */
    val statusLabel: String = "",
    /** A [DownloadState] name, or null when no download was ever asked for. */
    val downloadState: String? = null,
    /** 0 to 1 while downloading, when the server said how long the file is. */
    val downloadProgress: Float? = null,
    /** The episode's file on this phone. Play it instead of [mediaURL] when set. */
    val downloadPath: String? = null,
    val downloadError: String? = null,
    /** Margins friends shared on this item, how many are unheard, and who sent them. */
    val friendMarginCount: Int = 0,
    val newFriendMarginCount: Int = 0,
    val friendLine: String? = null,
    val addedAt: String? = null,
    val lastListenedAt: String? = null,
    val deletedAt: String? = null,
    /** "Draft 2": set when the document has more than one draft. An older draft shows only in a search. */
    val draftNumber: Int? = null,
    val olderDraft: Boolean = false,
    val draftAsked: Boolean = false,
    /** Finished by hand, so "Mark unfinished" can clear it. */
    val canMarkUnfinished: Boolean = false,
) {
    val kind: ItemKind get() = if (mediaType in setOf("text", "pdf", "epub")) ItemKind.Text else ItemKind.Audio
}

@Serializable
data class ItemCollection(
    val id: String,
    val name: String,
    val itemIds: List<String> = emptyList(),
    /** The member that sets the work for the others, shown first. */
    val assignmentItemId: String? = null,
)

/** One paragraph, heading or figure of a text item. Offsets are UTF-16, the same as Kotlin's and the packets'. */
@Serializable
data class TextBlock(
    val start: Int,
    val end: Int,
    val kind: Kind = Kind.Paragraph,
    val level: Int = 0,
    val imageURL: String? = null,
    /** For a recording's transcript: when this passage is said. */
    val startMs: Long? = null,
) {
    @Serializable
    enum class Kind { Heading, Paragraph, Quote, ListItem, Code, Figure, Table, Footnote }
}

@Serializable
data class ItemText(val itemId: String, val text: String, val blocks: List<TextBlock> = emptyList())

/** A chapter or a scene of a Listening Map. A text item uses [charStart]; a recording uses [startMs]. */
@Serializable
data class Chapter(val id: String, val title: String, val summary: String? = null, val startMs: Long? = null, val charStart: Int? = null)

/** The names of [LibraryItem.downloadState]. */
object DownloadState {
    const val WaitingForWiFi = "waiting_for_wifi"
    const val Downloading = "downloading"
    const val Available = "available_offline"
    const val StreamingOnly = "streaming_only"
    const val Failed = "failed"
    const val Evicted = "evicted"
}

/** The Library's filters, search and order. The defaults are the iPhone's everyday view. */
@Serializable
data class LibraryQuery(
    val query: String = "",
    val content: Content = Content.All,
    val listening: Listening = Listening.Unfinished,
    val offline: Offline = Offline.All,
    val shared: Shared = Shared.All,
    val sort: Sort = Sort.RecentlyAdded,
) {
    @Serializable
    enum class Content {
        @SerialName("all") All, @SerialName("text") Text, @SerialName("pdf") Pdf, @SerialName("epub") Epub,
        @SerialName("article") Article, @SerialName("podcast") Podcast, @SerialName("audiobook") Audiobook
    }
    @Serializable
    enum class Listening {
        @SerialName("all") Everything, @SerialName("unfinished") Unfinished, @SerialName("unplayed") Unplayed,
        @SerialName("in_progress") InProgress, @SerialName("completed") Completed
    }
    @Serializable
    enum class Offline {
        @SerialName("all") All, @SerialName("preparing") Preparing, @SerialName("ready_offline") ReadyOffline,
        @SerialName("needs_repreparation") NeedsRepreparation, @SerialName("online_only") OnlineOnly
    }
    @Serializable
    enum class Shared { @SerialName("all") All, @SerialName("from_others") FromOthers, @SerialName("new_to_me") NewToMe }
    @Serializable
    enum class Sort {
        @SerialName("recently_added") RecentlyAdded, @SerialName("recently_listened") RecentlyListened,
        @SerialName("published") Published, @SerialName("title") Title, @SerialName("progress") Progress
    }
}

@Serializable
data class LibraryListing(
    val items: List<LibraryItem> = emptyList(),
    /** For the "N finished hidden · Show" line at the end. */
    val finishedHidden: Int = 0,
    /** Everything is finished and no filter or search narrows the list. */
    val caughtUp: Boolean = false,
    /** What the Filter chip says, and whether it is filled. */
    val filterTitle: String = "Filter",
    val filtered: Boolean = false,
)

/** Where Continue starts an item. A recording uses [mediaTimeMs], text uses [charStart] (UTF-16, in [ItemText.text]). */
@Serializable
data class ListeningPlace(
    /** Null at a fresh start. Pass back what [ListeningPlaces.save] returns. */
    val sessionId: String? = null,
    val mediaTimeMs: Long? = null,
    val charStart: Int? = null,
    val percent: Int = 0,
    val speed: Float? = null,
    val finished: Boolean = false,
)

@Serializable
data class ListeningSession(
    val id: String,
    val createdAt: String? = null,
    val updatedAt: String? = null,
    val percent: Int = 0,
    val finished: Boolean = false,
    val mediaTimeMs: Long? = null,
    val marginCount: Int = 0,
    /** For a text session: where it stands, in [ItemText.text]'s UTF-16 offsets. */
    val charStart: Int? = null,
)

/** The listener's saved places, in the iPhone's session records. The player loads one to start and saves as it plays. */
interface ListeningPlaces {
    suspend fun place(itemId: String): ListeningPlace

    /**
     * Saves every few seconds while playing, and on pause, seek and stop. [ended] means the source played to its end.
     * Reaching 99% marks the item finished, as on iPhone.
     */
    suspend fun save(
        itemId: String,
        sessionId: String? = null,
        mediaTimeMs: Long? = null,
        charStart: Int? = null,
        durationMs: Long? = null,
        speed: Float? = null,
        ended: Boolean = false,
    ): ListeningPlace

    suspend fun sessions(itemId: String): List<ListeningSession>
}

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

    /** The list under [query]'s filters and order. [items] changing is the cue to ask again. */
    suspend fun query(query: LibraryQuery): LibraryListing = LibraryListing(search(query.query))
    suspend fun emptyTrash() {}
    suspend fun setFinished(itemId: String, finished: Boolean)
    suspend fun moveToTrash(itemIds: List<String>)
    suspend fun restore(itemIds: List<String>)
    suspend fun deleteForever(itemIds: List<String>)
    suspend fun saveCollection(id: String?, name: String, itemIds: List<String>): ItemCollection
    suspend fun deleteCollection(id: String)

    /** Names the collection's assignment, or clears it with null. */
    suspend fun setAssignment(collectionId: String, itemId: String?) {}
    suspend fun download(itemId: String)
    suspend fun removeDownload(itemId: String)
}
