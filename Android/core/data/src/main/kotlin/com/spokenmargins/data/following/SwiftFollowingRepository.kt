package com.spokenmargins.data.following

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.os.PowerManager
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonPrimitive
import java.io.File

/**
 * Following over the Swift core. Every change reloads what the open screens are watching.
 *
 * [importer] reads a post's web page when its feed carried no text, and downloads a paper's PDF; both only happen
 * when the listener asks to add that one thing.
 */
class SwiftFollowingRepository(private val context: Context, private val importer: Importer) : FollowingRepository {
    /** Moves on every write to the Library, ours or another repository's. */
    private val revision = StoreChanges.version
    private val refreshing = Mutex()

    private val state: Flow<State> = revision.map {
        call<State>("following.state").also { state -> FollowingRefresh.schedule(context, state.sources.isNotEmpty()) }
    }
    override val sources: Flow<List<FollowedSource>> = state.map { it.sources }.distinctUntilChanged()
    override val collections: Flow<List<SourceCollection>> = state.map { it.lists }.distinctUntilChanged()

    override fun show(sourceId: String): Flow<ShowDetail?> = revision.map {
        try {
            call<ShowDetail>("following.show", "sourceId" to sourceId)
        } catch (error: Exception) {
            if ((error as? com.spokenmargins.bridge.SwiftCoreException)?.code == "not_followed") null else throw error
        }
    }.distinctUntilChanged()

    override fun episodes(sourceId: String): Flow<List<FeedEpisode>> = show(sourceId).map { it?.episodes.orEmpty() }

    // Search and follow

    override suspend fun searchPodcasts(query: String): PodcastResults = call("following.search", "query" to query)

    override suspend fun search(query: String) = searchPodcasts(query).shows.mapNotNull { show ->
        show.feedURL?.let { SourceCandidate(show.title, it, show.author, show.artworkURL) }
    }

    override suspend fun follow(feedURL: String): FollowedSource {
        val followed = changing<Followed>("following.followFeed", "url" to feedURL)
        refreshPapersAndShows(force = false)
        return call<State>("following.state").sources.first { it.id == followed.sourceId }
    }

    override suspend fun followLink(link: String): FollowResult {
        // A Zotero or PubMed list first; anything else is a feed, a website or a Substack.
        var followed = changing<Followed>("following.papers.follow", "url" to link)
        if (followed.sourceId == null) followed = changing("following.follow", "url" to link)
        followed.invite?.let {
            openInvite(it)
            // Nothing to follow and nothing to choose: the Follow sheet closes.
            return FollowResult.Choose(emptyList())
        }
        val id = followed.sourceId
            ?: return FollowResult.Choose(followed.choices.map { SourceCandidate(it.title, it.url) })
        return FollowResult.Followed(id, followed.title.orEmpty(), followed.alreadyFollowed)
    }

    /** A book club invite opens its Join screen. Clubs are only in debug builds. */
    private fun openInvite(link: String) {
        check(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            "That’s a book club invite. Book clubs aren’t in this version of the app yet."
        }
        context.startActivity(
            Intent(Intent.ACTION_VIEW, Uri.parse(link)).setPackage(context.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
    }

    override suspend fun unfollow(sourceId: String): Undoable {
        if (isPaperList(sourceId)) {
            val banner = changing<Banner>("following.papers.unfollow", "sourceId" to sourceId)
            return Undoable(banner.message) { changing<JsonObject>("following.papers.restore", "sourceId" to sourceId) }
        }
        return restorable(changing("following.unfollow", "sourceId" to sourceId))
    }

    override suspend fun noMore(sourceId: String): Undoable {
        val hidden = changing<Unfollowed>("following.noMore", "sourceId" to sourceId)
        return restorable(hidden)
    }

    private fun restorable(unfollowed: Unfollowed) = Undoable(unfollowed.message) {
        changing<Unfollowed, Followed>("following.restore", unfollowed)
    }

    override suspend fun setQuiet(sourceId: String, quiet: Boolean): Undoable {
        if (isPaperList(sourceId)) {
            changing<JsonObject>("following.papers.setQuiet", "sourceId" to sourceId, "quiet" to quiet)
            return Undoable("") { setQuiet(sourceId, !quiet) }
        }
        val banner = changing<Banner>("following.setQuiet", "sourceId" to sourceId, "quiet" to quiet)
        return Undoable(banner.message) { setQuiet(sourceId, !quiet) }
    }

    override suspend fun setAutoAdd(sourceId: String, everything: Boolean) {
        changing<JsonObject>("following.setAutoAdd", "sourceId" to sourceId, "addEverything" to everything)
    }

    override suspend fun markSeen(sourceId: String) {
        changing<JsonObject>("following.looked", "sourceId" to sourceId, "opening" to true)
    }

    override suspend fun leave(sourceId: String) {
        changing<JsonObject>("following.looked", "sourceId" to sourceId, "opening" to false)
    }

    override suspend fun refresh(force: Boolean) {
        refreshPapersAndShows(force)
    }

    private suspend fun refreshPapersAndShows(force: Boolean) = refreshing.withLock {
        val saving = context.getSystemService(PowerManager::class.java)?.isPowerSaveMode == true
        try {
            call<Refreshed>("following.refresh", "force" to force, "firstScreenOnly" to (saving && !force))
                .transcripts.forEach { PublisherTranscripts.fetchLater(it) }
            call<JsonObject>("following.papers.refresh", "force" to force, "firstScreenOnly" to false)
        } finally {
            reload()
        }
    }

    // Adding to the Library

    override suspend fun addToLibrary(episodeId: String): String {
        val added = changing<Added>("following.add", "entryId" to episodeId, "listenerStarted" to true)
        added.itemId?.let {
            PublisherTranscripts.fetchLater(added.transcript)
            return it
        }
        val page = added.needsPage ?: error("This couldn't be added.")
        val itemId = importLink(page)
        changing<JsonObject>("following.addedElsewhere", "entryId" to episodeId, "itemId" to itemId)
        return itemId
    }

    private suspend fun importLink(url: String): String = when (val result = importer.import(ImportRequest.Link(url))) {
        is ImportResult.Added -> result.itemId
        is ImportResult.Failed -> error(result.message)
        else -> error("This couldn't be added.")
    }

    override suspend fun addFoundEpisode(url: String): String {
        val added = changing<Added>("following.addEpisodeLink", "url" to url)
        PublisherTranscripts.fetchLater(added.transcript)
        return added.itemId ?: error("This couldn't be added.")
    }

    override suspend fun dismiss(episodeId: String): Undoable {
        val dismissed = changing<Dismissed>("following.dismiss", "entryId" to episodeId)
        return Undoable(dismissed.message) { changing<Dismissed, JsonObject>("following.undoDismiss", dismissed) }
    }

    // Starter catalog

    override suspend fun catalog(refresh: Boolean): StarterCatalog {
        val bundled = withContext(Dispatchers.IO) {
            File(context.cacheDir, "bundled-catalog.json").also { file ->
                context.assets.open("catalog.json").use { from -> file.outputStream().use { from.copyTo(it) } }
            }
        }
        return call("following.catalog", "bundledPath" to bundled.path, "refresh" to refresh)
    }

    // Collections

    override suspend fun createCollection(name: String, sourceId: String?): String? =
        changing<ListChange>("following.lists.create", "name" to name, "sourceId" to sourceId).problem

    override suspend fun renameCollection(id: String, name: String): String? =
        changing<ListChange>("following.lists.rename", "listId" to id, "name" to name).problem

    override suspend fun deleteCollection(id: String) {
        changing<JsonObject>("following.lists.delete", "listId" to id)
    }

    override suspend fun setInCollection(collectionId: String, sourceId: String, member: Boolean) {
        changing<JsonObject>("following.lists.member", "listId" to collectionId, "sourceId" to sourceId, "isMember" to member)
    }

    // Hear less

    override suspend fun hearLessChoices(sourceId: String, episodeId: String?): HearLessChoices =
        call("following.hearLess.choices", "sourceId" to sourceId, "entryId" to episodeId)

    override suspend fun toggleSkipWord(sourceId: String, word: String): Undoable {
        val banner = changing<Banner>("following.hearLess.toggleWord", "sourceId" to sourceId, "word" to word)
        return Undoable(banner.message) {
            changing<Banner>("following.hearLess.toggleWord", "sourceId" to sourceId, "word" to word)
        }
    }

    override suspend fun hearLessRules(): HearLessRuleList = call("following.rules")

    override suspend fun showAgain(show: HiddenShow) {
        changing<JsonObject>("following.rules.showAgain", "feedKey" to show.feedKey)
    }

    override suspend fun bringBack(episode: PassedEpisode) {
        changing<JsonObject>("following.rules.bringBack", "feedKey" to episode.feedKey, "entryKey" to episode.entryKey)
    }

    override suspend fun setRuleOn(ruleId: String, on: Boolean) {
        changing<JsonObject>("following.rules.setOn", "ruleId" to ruleId, "on" to on)
    }

    override suspend fun deleteRule(ruleId: String) {
        changing<JsonObject>("following.rules.delete", "ruleId" to ruleId, "on" to false)
    }

    // OPML

    override suspend fun previewOpml(path: String): OpmlPreview = call("following.opml.preview", "path" to path)

    override suspend fun importOpml(path: String, chosen: List<OpmlShow>, progress: (Int, Int) -> Unit): OpmlImportResult {
        val followed = mutableListOf<String>()
        val failed = mutableListOf<Pair<OpmlShow, String>>()
        try {
            chosen.forEachIndexed { index, show ->
                progress(index, chosen.size)
                try {
                    call<Followed>("following.followFeed", "url" to show.url)
                    followed += show.url
                } catch (error: com.spokenmargins.bridge.SwiftCoreException) {
                    failed += show to error.message.orEmpty()
                }
            }
            call<JsonObject>("following.opml.finish", "path" to path, "followedURLs" to followed)
        } finally {
            reload()
        }
        return OpmlImportResult(followed.size, failed)
    }

    override suspend fun importOpml(path: String) = importOpml(path, previewOpml(path).toFollow).followed

    override suspend fun exportOpml(): String {
        val folder = File(context.cacheDir, "export").apply { mkdirs() }
        return call<Exported>("following.opml.export", "path" to File(folder, "Following.opml").path).path
    }

    // Reading lists

    override suspend fun paperList(sourceId: String): PaperList =
        call<PaperList>("following.papers.show", "sourceId" to sourceId).also { reload() }

    override suspend fun addPaper(sourceId: String, paperId: String): PaperAdded {
        val pdf = call<PaperList>("following.papers.show", "sourceId" to sourceId).papers.firstOrNull { it.id == paperId }
            ?.takeIf { it.itemId == null }?.pdfURL
        // The open-access PDF when there is one, and the abstract when it can't be had.
        if (pdf != null) {
            val result = importer.import(ImportRequest.Link(pdf))
            // Only an item that is really in the Library counts.
            if (result is ImportResult.Added && call<JsonObject>("following.hasItem", "itemId" to result.itemId)["saved"]
                    ?.jsonPrimitive?.boolean == true
            ) return PaperAdded(result.itemId).also { reload() }
        }
        val added = changing<Added>("following.papers.add", "sourceId" to sourceId, "paperId" to paperId)
        return PaperAdded(added.itemId, added.needsPage)
    }

    // The bridge

    private fun reload() = StoreChanges.changed()

    private suspend fun isPaperList(id: String) = call<State>("following.state").sources.any { it.id == id && it.isPaperList }

    private suspend inline fun <reified O> call(method: String, vararg fields: Pair<String, Any?>): O =
        SwiftCore.call<JsonObject, O>(method, json(fields))

    private suspend inline fun <reified O> changing(method: String, vararg fields: Pair<String, Any?>): O =
        call<O>(method, *fields).also { reload() }

    private suspend inline fun <reified I, reified O> changing(method: String, input: I): O =
        SwiftCore.call<I, O>(method, input).also { reload() }

    private fun json(fields: Array<out Pair<String, Any?>>) = JsonObject(buildMap {
        for ((name, value) in fields) when (value) {
            null -> {}
            is String -> put(name, JsonPrimitive(value))
            is Boolean -> put(name, JsonPrimitive(value))
            is List<*> -> put(name, JsonArray(value.map { JsonPrimitive(it as String) }))
            else -> error("unsupported field $name")
        }
    })

    @Serializable private data class State(val sources: List<FollowedSource>, val lists: List<SourceCollection>)
    @Serializable private data class Choice(val title: String, val url: String)
    @Serializable private data class Followed(
        val sourceId: String? = null, val title: String? = null, val alreadyFollowed: Boolean = false, val choices: List<Choice> = emptyList(),
        val invite: String? = null)
    @Serializable private data class Unfollowed(val feedURL: String, val listIds: List<String>, val message: String)
    @Serializable private data class Dismissed(val entryId: String, val previous: String, val message: String)
    @Serializable private data class Banner(val message: String)
    @Serializable private data class Added(val itemId: String? = null, val needsPage: String? = null, val transcript: PendingTranscript? = null)
    @Serializable private data class ListChange(val listId: String? = null, val problem: String? = null)
    @Serializable private data class Exported(val path: String)
}
