package com.spokenmargins.importing

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.spokenmargins.contracts.EpisodeChoice
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import com.spokenmargins.contracts.LibraryRepository
import com.spokenmargins.contracts.LinkList
import com.spokenmargins.contracts.Pasted
import com.spokenmargins.contracts.Show
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.io.File

/** One thing that is now in the Library. */
data class AddedItem(val itemId: String, val title: String, val alreadyHere: Boolean, val show: Show? = null) {
    val headline: String get() = if (alreadyHere) "Already in your Library" else "Added to Library"
}

/** A link that matches more than one episode, waiting for the listener. */
data class EpisodeReview(val url: String, val episodes: List<EpisodeChoice>)

data class ImportState(
    /** What is being added, or null when nothing is. */
    val working: String? = null,
    val added: List<AddedItem> = emptyList(),
    /** A sentence for each thing that couldn't be added. */
    val problems: List<String> = emptyList(),
    val review: EpisodeReview? = null,
    /** A friend's packet or link to open on the arrival screen; cleared once it has been. */
    val packet: String? = null,
    /** A book club invite to open Join for; cleared once it has been. */
    val invite: String? = null,
    /** Shows a link list suggests following. */
    val follows: List<Show> = emptyList(),
    /** Something worth saying that isn't a problem, such as entries a link list skipped. */
    val note: String? = null,
)

/** Something to import. [name] is what to call it if it fails. */
data class Incoming(val request: ImportRequest, val name: String? = null)

/** Runs imports one after another and keeps what came of them through a rotation. */
class ImportModel(
    private val importer: Importer,
    scope: CoroutineScope? = null,
    private val inbox: ImportInbox? = null,
    /** Gathers a titled link list's items; null where collections can't be made. */
    private val library: LibraryRepository? = null,
) : ViewModel() {
    private val mutable = MutableStateFlow(ImportState())
    val state = mutable.asStateFlow()
    private val scope = scope ?: viewModelScope

    /** Pasted words, sorted by iPhone's rules into a link or text to read. */
    fun paste(content: String) {
        if (mutable.value.working != null) return
        begin("Reading what you pasted…")
        scope.launch {
            when (val found = importer.classify(content)) {
                is Pasted.Link -> run(listOf(Incoming(ImportRequest.Link(found.url))))
                is Pasted.Text -> run(listOf(Incoming(ImportRequest.PlainText(null, content))))
                is Pasted.Unusable -> mutable.update { it.copy(working = null, problems = listOf(found.message)) }
                is Pasted.ClubInvite -> invited(found.link)
            }
        }
    }

    fun add(incoming: List<Incoming>) {
        if (mutable.value.working != null || incoming.isEmpty()) return
        begin("Adding…")
        scope.launch { run(incoming) }
    }

    fun add(request: ImportRequest) = add(listOf(Incoming(request)))

    /**
     * Copies what another app handed over, then adds it. Done here, not by a screen, so turning the phone during a
     * long copy doesn't lose it. [unreadable] is what to say about a file that couldn't be read.
     */
    fun addCopies(count: Int, unreadable: String, copy: suspend (Int) -> ImportRequest.File?) {
        if (mutable.value.working != null || count == 0) return
        begin("Adding…")
        scope.launch {
            val copies = (0 until count).map { copy(it) }
            run(copies.filterNotNull().map { Incoming(it) })
            if (copies.any { it == null }) report(unreadable)
        }
    }

    /** What another app shared as words: a lone link is added as a link, anything else as text with its subject. */
    fun addShared(text: String, subject: String?) {
        if (mutable.value.working != null) return
        begin("Adding…")
        scope.launch {
            val found = importer.classify(text)
            if (found is Pasted.ClubInvite) return@launch invited(found.link)
            val request = if (found is Pasted.Link) ImportRequest.Link(found.url) else ImportRequest.PlainText(subject, text)
            run(listOf(Incoming(request)))
        }
    }

    private fun invited(link: String) = mutable.update { it.copy(working = null, invite = link) }

    fun inviteOpened() = mutable.update { it.copy(invite = null) }

    fun choose(episode: EpisodeChoice) {
        val review = mutable.value.review ?: return
        add(ImportRequest.Link(review.url, episode.audioURL))
    }

    /** A show from a link list has been followed. */
    fun followedSuggestion(show: Show) = mutable.update { it.copy(follows = it.follows - show) }

    fun cancelReview() = mutable.update { it.copy(review = null) }

    fun packetOpened() = mutable.update { it.copy(packet = null) }

    /** A problem found before there was anything to import, such as a file that couldn't be copied. */
    fun report(problem: String) = mutable.update { it.copy(working = null, problems = it.problems + problem) }

    fun followed() = mutable.update { state -> state.copy(added = state.added.map { it.copy(show = null) }) }

    private fun begin(working: String) = mutable.update { ImportState(working = working) }

    private suspend fun run(all: List<Incoming>) {
        all.forEachIndexed { index, incoming ->
            val name = incoming.name ?: (incoming.request as? ImportRequest.File)?.displayName
            mutable.update {
                val count = if (all.size > 1) " ${index + 1} of ${all.size}" else ""
                it.copy(working = "Adding$count${name?.let { n -> " $n" }.orEmpty()}…")
            }
            val file = incoming.request as? ImportRequest.File
            val list = file?.takeIf { it.displayName.endsWith(".json", ignoreCase = true) }?.let { importer.linkList(it.path) }
            val result = if (list == null) one(incoming.request, name, batch = all.size > 1) else addList(list)
            // A copy made for this import is done with, unless the arrival screen still has to read it.
            if (result !is ImportResult.Packet) file?.let { removeCopy(it.path) }
        }
        mutable.update { it.copy(working = null) }
    }

    /** Imports one thing, shows what came of it and keeps a failed link in the inbox. */
    private suspend fun one(request: ImportRequest, name: String?, batch: Boolean): ImportResult {
        val result = importer.import(request)
        if (request is ImportRequest.Link) {
            if (result is ImportResult.Failed) inbox?.failed(request.url, result.message) else inbox?.remove(request.url)
        }
        mutable.update { state ->
            when (result) {
                is ImportResult.Added -> state.copy(
                    added = state.added + AddedItem(
                        result.itemId, result.title ?: name ?: "Your item", result.alreadyHere, result.show,
                    ),
                )
                is ImportResult.Failed -> state.copy(
                    problems = state.problems + if (batch && name != null) "$name\n${result.message}" else result.message,
                )
                is ImportResult.Packet -> state.copy(packet = result.path)
                is ImportResult.Choose -> state.copy(review = EpisodeReview(result.url, result.episodes))
                is ImportResult.Feed -> state.copy(
                    problems = state.problems + "${result.title} is a show. Follow it from the Following tab.",
                )
            }
        }
        return result
    }

    /** A link list: each link in order, a collection when the list has a title, and its shows offered for following. */
    private suspend fun addList(list: LinkList): ImportResult? {
        list.problem?.let { problem ->
            mutable.update { it.copy(problems = it.problems + problem) }
            return null
        }
        val items = mutableListOf<String>()
        val links = list.entries.filterNot { it.follow }
        links.forEachIndexed { index, entry ->
            mutable.update { it.copy(working = "Adding link ${index + 1} of ${links.size}…") }
            val result = one(ImportRequest.Link(entry.url), entry.title ?: entry.url, batch = true)
            if (result is ImportResult.Added) items += result.itemId
        }
        val title = list.title
        val collections = library
        val collected = if (title != null && items.isNotEmpty() && collections != null) {
            runCatching { collections.saveCollection(null, title, items) }.isSuccess
        } else false
        mutable.update { state ->
            state.copy(
                follows = state.follows + list.entries.filter { it.follow }.map { Show(it.url, it.title ?: it.url) },
                note = listOfNotNull(list.note, "Saved as the collection $title.".takeIf { collected }).joinToString(" ")
                    .ifEmpty { null },
            )
        }
        return null
    }

    private fun removeCopy(path: String) {
        val folder = File(path).parentFile ?: return
        if (folder.name.startsWith(IncomingFiles.FOLDER_PREFIX)) folder.deleteRecursively()
    }
}
