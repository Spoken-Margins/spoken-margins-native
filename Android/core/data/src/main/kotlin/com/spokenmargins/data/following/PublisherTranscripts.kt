package com.spokenmargins.data.following

import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement

/** An added episode and the transcript files its publisher names. [links] go back to the core as it gave them. */
@Serializable
data class PendingTranscript(val itemId: String, val links: JsonElement)

/** What a refresh leaves to do: the episodes it added whose transcripts are still to be fetched. */
@Serializable
internal data class Refreshed(val transcripts: List<PendingTranscript> = emptyList())

/**
 * Fetches a publisher's transcript after an episode is added, as iPhone does. `library.transcript` then has its words.
 * Following and importing both use it. A transcript that can't be had is not an error: the episode plays without one.
 */
object PublisherTranscripts {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Without holding up the add. */
    fun fetchLater(pending: PendingTranscript?) {
        if (pending != null) scope.launch { fetch(pending) }
    }

    suspend fun fetch(pending: PendingTranscript) {
        val attached = runCatching {
            SwiftCore.call<PendingTranscript, Attached>("following.transcript.fetch", pending).attached
        }.getOrDefault(false)
        if (attached) StoreChanges.changed()
    }

    @Serializable
    private data class Attached(val attached: Boolean)
}
