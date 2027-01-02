package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.Serializable

/** One row of the Following tab: a show, or a reading list of papers ([isPaperList]). */
@Serializable
data class FollowedSource(
    val id: String,
    val title: String,
    val feedURL: String,
    val artworkURL: String? = null,
    val quiet: Boolean = false,
    val newCount: Int = 0,
    val newestTitle: String? = null,
    val newestAt: String? = null,
    /** How many new episodes the listener's "more like this" rules picked out. */
    val pickCount: Int = 0,
    /** The episode ▶ plays: the newest one not yet heard. Null when there is nothing to play. */
    val playEpisodeId: String? = null,
    /** Set when that episode is already in the Library. */
    val playItemId: String? = null,
    /** The newest episode is in the Library. */
    val inLibrary: Boolean = false,
    val isPodcast: Boolean = true,
    val isPaperList: Boolean = false,
    /** A reading list's line, such as "Zotero · 4 new papers". */
    val detail: String? = null,
    val listIds: List<String> = emptyList(),
)

@Serializable
data class FeedEpisode(
    val id: String,
    val sourceId: String,
    val title: String,
    val url: String? = null,
    val audioURL: String? = null,
    val artworkURL: String? = null,
    val summary: String? = null,
    val publishedAt: String? = null,
    val durationMs: Long? = null,
    val isNew: Boolean = false,
    /** Set once the entry is in the Library. */
    val itemId: String? = null,
    val isPick: Boolean = false,
    /** The rule word that skipped it. */
    val skippedWord: String? = null,
    /** Skipped by a rule or passed on: listed apart and never counted as new. */
    val isSetAside: Boolean = false,
)

@Serializable
data class ShowDetail(
    val source: FollowedSource,
    val followedAt: String,
    /** "Add everything new" rather than "Let me pick". */
    val autoAdd: Boolean = false,
    val hearLessSummary: String = "Nothing yet",
    val upNextId: String? = null,
    val episodes: List<FeedEpisode> = emptyList(),
)

/** A named group of followed shows, shown as a chip. */
@Serializable
data class SourceCollection(val id: String, val name: String, val sourceIds: List<String> = emptyList())

@Serializable
data class SourceCandidate(val title: String, val feedURL: String, val author: String? = null, val artworkURL: String? = null)

@Serializable
data class FoundShow(
    val title: String,
    /** Null for a show with no public feed; [reason] says why it can't be followed. */
    val feedURL: String? = null,
    val author: String? = null,
    val artworkURL: String? = null,
    val reason: String = "",
)

@Serializable
data class FoundEpisode(
    val title: String,
    val show: String? = null,
    val url: String,
    val artworkURL: String? = null,
    val publishedAt: String? = null,
    val durationMs: Long? = null,
)

@Serializable
data class PodcastResults(
    val shows: List<FoundShow> = emptyList(),
    val episodes: List<FoundEpisode> = emptyList(),
    val showsFirst: Boolean = true,
)

sealed interface FollowResult {
    data class Followed(val sourceId: String, val title: String, val alreadyFollowed: Boolean) : FollowResult
    /** The site offers several feeds. */
    data class Choose(val choices: List<SourceCandidate>) : FollowResult
}

/** Something just done, the sentence that says so, and how to take it back. */
class Undoable(val message: String, val undo: (suspend () -> Unit)? = null)

@Serializable
data class CatalogSubject(val id: String, val title: String)

@Serializable
data class CatalogEntry(
    val id: String,
    val title: String,
    val author: String? = null,
    val feedURL: String,
    val artworkURL: String? = null,
    val summary: String? = null,
    val subjects: List<String> = emptyList(),
    val followed: Boolean = false,
)

@Serializable
data class CatalogPack(val id: String, val title: String, val summary: String, val entryIds: List<String>)

@Serializable
data class StarterCatalog(
    val subjects: List<CatalogSubject> = emptyList(),
    val entries: List<CatalogEntry> = emptyList(),
    val packs: List<CatalogPack> = emptyList(),
)

@Serializable
data class HearLessWord(val word: String, val isSkipped: Boolean)

@Serializable
data class HearLessChoices(
    val showTitle: String,
    /** False on the show's own screen, which has no "Not this episode". */
    val offersEpisode: Boolean,
    val words: List<HearLessWord> = emptyList(),
    val isQuiet: Boolean = false,
    /** Said before "No more" when the show is in collections; empty otherwise. */
    val noMoreMessage: String = "",
)

@Serializable
data class QuietShow(val id: String, val title: String)

@Serializable
data class HiddenShow(val feedKey: String, val title: String)

@Serializable
data class PassedEpisode(val feedKey: String, val entryKey: String, val title: String)

@Serializable
data class SkipRule(val id: String, val words: String, val show: String? = null, val isOn: Boolean)

@Serializable
data class HearLessRuleList(
    val quiet: List<QuietShow> = emptyList(),
    val hidden: List<HiddenShow> = emptyList(),
    val passed: List<PassedEpisode> = emptyList(),
    val rules: List<SkipRule> = emptyList(),
)

@Serializable
data class OpmlShow(val title: String, val url: String)

@Serializable
data class OpmlPreview(
    val toFollow: List<OpmlShow> = emptyList(),
    val alreadyFollowed: Int = 0,
    val unusable: Int = 0,
    val listNames: List<String> = emptyList(),
)

/** The written file, and how many private feeds it leaves out. */
@Serializable
data class OpmlExport(val path: String, val withheldPrivate: Int = 0)

data class OpmlImportResult(val followed: Int, val failed: List<Pair<OpmlShow, String>> = emptyList())

@Serializable
data class Paper(
    val id: String,
    val title: String,
    val authors: String = "",
    val citation: String = "",
    val pageURL: String? = null,
    val pdfURL: String? = null,
    val itemId: String? = null,
    val hasAbstract: Boolean = false,
)

@Serializable
data class PaperList(val id: String, val title: String, val quiet: Boolean = false, val papers: List<Paper> = emptyList())

/** A paper added to the Library, or the web page to open when there is nothing to add. */
data class PaperAdded(val itemId: String? = null, val webPage: String? = null)

/** Failures throw with a sentence the listener can read as the message. */
interface FollowingRepository {
    /** Sorted by newest episode, quiet sources last. */
    val sources: Flow<List<FollowedSource>>
    val collections: Flow<List<SourceCollection>>

    fun episodes(sourceId: String): Flow<List<FeedEpisode>>
    /** Null once the show is no longer followed. */
    fun show(sourceId: String): Flow<ShowDetail?>

    suspend fun search(query: String): List<SourceCandidate>
    suspend fun searchPodcasts(query: String): PodcastResults

    /** Follows a feed address from the catalog or search. */
    suspend fun follow(feedURL: String): FollowedSource
    /** Follows whatever was pasted: a feed, a website, a Substack, a Zotero or PubMed list. */
    suspend fun followLink(link: String): FollowResult
    suspend fun unfollow(sourceId: String): Undoable
    suspend fun setQuiet(sourceId: String, quiet: Boolean): Undoable
    suspend fun setAutoAdd(sourceId: String, everything: Boolean)

    /** Call when a show's screen opens, and [leave] when it goes: "new" is counted from then. */
    suspend fun markSeen(sourceId: String)
    suspend fun leave(sourceId: String)
    suspend fun refresh(force: Boolean = false)

    /** Puts an episode or post in the Library and returns its item id. */
    suspend fun addToLibrary(episodeId: String): String
    /** Adds an episode found by search. */
    suspend fun addFoundEpisode(url: String): String
    /** "Not this episode". */
    suspend fun dismiss(episodeId: String): Undoable

    suspend fun catalog(refresh: Boolean = false): StarterCatalog

    /** Returns why the name was refused, or null. */
    suspend fun createCollection(name: String, sourceId: String? = null): String?
    suspend fun renameCollection(id: String, name: String): String?
    suspend fun deleteCollection(id: String)
    suspend fun setInCollection(collectionId: String, sourceId: String, member: Boolean)

    suspend fun hearLessChoices(sourceId: String, episodeId: String? = null): HearLessChoices
    suspend fun toggleSkipWord(sourceId: String, word: String): Undoable
    suspend fun noMore(sourceId: String): Undoable
    suspend fun hearLessRules(): HearLessRuleList
    suspend fun showAgain(show: HiddenShow)
    suspend fun bringBack(episode: PassedEpisode)
    suspend fun setRuleOn(ruleId: String, on: Boolean)
    suspend fun deleteRule(ruleId: String)

    suspend fun previewOpml(path: String): OpmlPreview
    suspend fun importOpml(path: String, chosen: List<OpmlShow>, progress: (Int, Int) -> Unit = { _, _ -> }): OpmlImportResult
    /** Follows every new show in the file and returns how many. */
    suspend fun importOpml(path: String): Int
    /** Writes Following.opml. */
    suspend fun exportOpml(): OpmlExport

    suspend fun paperList(sourceId: String): PaperList
    suspend fun addPaper(sourceId: String, paperId: String): PaperAdded
}
