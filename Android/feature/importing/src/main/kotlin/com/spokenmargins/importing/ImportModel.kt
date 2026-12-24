package com.spokenmargins.importing

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.spokenmargins.contracts.EpisodeChoice
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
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
)

/** Something to import. [name] is what to call it if it fails. */
data class Incoming(val request: ImportRequest, val name: String? = null)

/** Runs imports one after another and keeps what came of them through a rotation. */
class ImportModel(private val importer: Importer, scope: CoroutineScope? = null) : ViewModel() {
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
            }
        }
    }

    fun add(incoming: List<Incoming>) {
        if (mutable.value.working != null || incoming.isEmpty()) return
        begin("Adding…")
        scope.launch { run(incoming) }
    }

    fun add(request: ImportRequest) = add(listOf(Incoming(request)))

    fun choose(episode: EpisodeChoice) {
        val review = mutable.value.review ?: return
        add(ImportRequest.Link(review.url, episode.audioURL))
    }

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
            val result = importer.import(incoming.request)
            mutable.update { state ->
                when (result) {
                    is ImportResult.Added -> state.copy(
                        added = state.added + AddedItem(
                            result.itemId, result.title ?: name ?: "Your item", result.alreadyHere, result.show,
                        ),
                    )
                    is ImportResult.Failed -> state.copy(
                        problems = state.problems + if (all.size > 1 && name != null) "$name\n${result.message}" else result.message,
                    )
                    is ImportResult.Packet -> state.copy(packet = result.path)
                    is ImportResult.Choose -> state.copy(review = EpisodeReview(result.url, result.episodes))
                    is ImportResult.Feed -> state.copy(
                        problems = state.problems + "${result.title} is a show. Follow it from the Following tab.",
                    )
                }
            }
            // A copy made for this import is done with, unless the arrival screen still has to read it.
            if (result !is ImportResult.Packet) (incoming.request as? ImportRequest.File)?.let { removeCopy(it.path) }
        }
        mutable.update { it.copy(working = null) }
    }

    private fun removeCopy(path: String) {
        val folder = File(path).parentFile ?: return
        if (folder.name.startsWith(IncomingFiles.FOLDER_PREFIX)) folder.deleteRecursively()
    }
}
