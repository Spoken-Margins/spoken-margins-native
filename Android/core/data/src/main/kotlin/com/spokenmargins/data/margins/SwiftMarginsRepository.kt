package com.spokenmargins.data.margins

import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.MarginsRepository
import com.spokenmargins.contracts.RecordingFiles
import com.spokenmargins.contracts.StoreChanges
import com.spokenmargins.contracts.Transcriber
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.emitAll
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import java.util.concurrent.ConcurrentHashMap

/**
 * The listener's Margins and friends', from the Library the iPhone's code keeps. A spoken Margin is stored at once and
 * gets its words afterwards, on this phone only.
 */
class SwiftMarginsRepository(
    private val transcriber: Transcriber,
    private val files: RecordingFiles = RecordingFiles.None,
    private val transcribeEnabled: suspend () -> Boolean = { true },
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) : MarginsRepository {
    private val state = MutableStateFlow(emptyList<Margin>())
    private val writes = Mutex()
    private var recovered = false

    private val reads = Mutex()

    /** Read again whenever anything writes to the Library: a friend's packet, a deleted item. */
    override val all: Flow<List<Margin>> = flow {
        coroutineScope {
            val seen = StoreChanges.version.value
            load()
            launch { StoreChanges.version.collect { if (it != seen) refresh() } }
            emitAll(state)
        }
    }

    override fun forItem(itemId: String): Flow<List<Margin>> =
        all.map { margins -> margins.filter { it.itemId == itemId } }.distinctUntilChanged()

    override suspend fun refresh() {
        // One read at a time, so an older one can't land on top of a newer one.
        reads.withLock {
            val rows: List<Margin> = SwiftCore.call("margins.list", ListInput())
            // Lengths are read from the files, so off the caller's thread, and once each.
            state.value = withContext(Dispatchers.IO) {
                rows.map { margin ->
                    val path = margin.audioPath
                    if (path != null && margin.audioDurationMs == null) margin.copy(audioDurationMs = duration(path)) else margin
                }
            }
        }
    }

    private val durations = ConcurrentHashMap<String, Long>()

    private fun duration(path: String): Long? = durations[path] ?: files.durationMs(path)?.also { durations[path] = it }

    /** After a write of ours: everyone who reads the Library hears of it, and the caller sees it on return. */
    private suspend fun wrote() {
        StoreChanges.changed()
        refresh()
    }

    /** The first read also settles words an earlier run never finished and saves recordings it never stored. */
    private suspend fun load() {
        writes.withLock {
            if (!recovered) {
                SwiftCore.call<JsonElement>("margins.settleTranscriptions")
                for (unsaved in runCatching { files.unsaved() }.getOrDefault(emptyList())) {
                    // One bad recording stays where it is and is tried again next launch; the rest are still saved.
                    runCatching {
                        if (SwiftCore.call<Audio, Boolean>("margins.namesAudio", Audio(unsaved.path))) {
                            files.saved(unsaved.path)
                        } else {
                            val draft = unsaved.draft
                            store(draft.itemId, draft.place, unsaved.path, draft.replyToId)
                        }
                    }
                }
                recovered = true
            }
        }
        refresh()
    }

    override suspend fun addWritten(itemId: String, place: MarginPlace, text: String, replyToId: String?): Margin {
        val margin: Margin = SwiftCore.call("margins.addWritten", AddWritten(itemId, place, text, replyToId))
        wrote()
        return margin
    }

    override suspend fun addSpoken(itemId: String, place: MarginPlace, audioPath: String, replyToId: String?): Margin {
        val margin = writes.withLock { store(itemId, place, audioPath, replyToId) }
        wrote()
        return margin
    }

    private suspend fun store(itemId: String, place: MarginPlace, audioPath: String, replyToId: String?): Margin {
        val byPhrase = files.endedByPhrase(audioPath)
        val margin: Margin = SwiftCore.call("margins.addSpoken", AddSpoken(itemId, place, audioPath, replyToId))
        files.saved(audioPath)
        scope.launch { writeWords(margin.id, audioPath, byPhrase) }
        return margin.copy(audioDurationMs = duration(audioPath))
    }

    private suspend fun writeWords(id: String, path: String, endedByPhrase: Boolean) {
        val transcript = if (transcribeEnabled() && transcriber.available()) {
            runCatching { transcriber.transcribe(path) }.getOrNull()
        } else {
            null
        }
        // The Margin may have been deleted with its item while the words were made; then there is nothing to write.
        runCatching {
            if (transcript == null) {
                SwiftCore.call<Id, JsonElement>("margins.transcriptionFailed", Id(id))
            } else {
                val words = transcript.words.map { Word(it.text, it.startMs, it.endMs) }
                val reply: Cut = SwiftCore.call(
                    "margins.transcribed", Transcribed(id, transcript.text, words, transcript.locale, endedByPhrase))
                reply.cutAtMs?.let {
                    files.trim(path, it)
                    durations.clear()
                }
            }
        }
        wrote()
    }

    override suspend fun mark(itemId: String, place: MarginPlace) =
        change("margins.mark", Mark(itemId, place), Mark.serializer())

    override suspend fun retryTranscription(id: String) {
        val pending: Pending = SwiftCore.call("margins.retryTranscription", Id(id))
        wrote()
        scope.launch { writeWords(pending.id, pending.audioPath, endedByPhrase = false) }
    }

    override suspend fun editText(id: String, text: String) = change("margins.editText", Edit(id, text), Edit.serializer())
    override suspend fun setStarred(id: String, starred: Boolean) = change("margins.setStarred", Flag(id, starred), Flag.serializer())
    override suspend fun markHeard(id: String) = change("margins.markHeard", Id(id), Id.serializer())
    override suspend fun delete(id: String) = change("margins.delete", Id(id), Id.serializer())
    override suspend fun undoDelete(id: String) = change("margins.undoDelete", Id(id), Id.serializer())
    override suspend fun setReadAloud(id: String, on: Boolean) = change("margins.setReadAloud", Flag(id, on), Flag.serializer())
    override suspend fun useTidy(id: String, text: String?) = change("margins.useTidy", UseTidy(id, text), UseTidy.serializer())
    override suspend fun tidyProposal(id: String): String? = SwiftCore.call<Id, Proposal>("margins.tidyProposal", Id(id)).text

    private suspend fun <I> change(method: String, input: I, type: kotlinx.serialization.KSerializer<I>) {
        SwiftCore.call(method, input, type, JsonElement.serializer())
        wrote()
    }

    @Serializable private data class ListInput(val itemId: String? = null)
    @Serializable private data class Id(val id: String)
    @Serializable private data class Mark(val itemId: String, val place: MarginPlace)
    @Serializable private data class Audio(val audioPath: String)
    @Serializable private data class AddWritten(val itemId: String, val place: MarginPlace, val text: String, val replyToId: String?)
    @Serializable private data class AddSpoken(val itemId: String, val place: MarginPlace, val audioPath: String, val replyToId: String?)
    @Serializable private data class Edit(val id: String, val text: String)
    @Serializable private data class Flag(val id: String, val on: Boolean)
    @Serializable private data class Word(val text: String, val startMs: Long, val endMs: Long)
    @Serializable private data class Transcribed(
        val id: String, val text: String, val words: List<Word>, val locale: String?, val endedByPhrase: Boolean)
    @Serializable private data class Cut(val cutAtMs: Long? = null)
    @Serializable private data class Proposal(val text: String? = null)
    @Serializable private data class UseTidy(val id: String, val text: String?)
    @Serializable private data class Pending(val id: String, val audioPath: String)
}
