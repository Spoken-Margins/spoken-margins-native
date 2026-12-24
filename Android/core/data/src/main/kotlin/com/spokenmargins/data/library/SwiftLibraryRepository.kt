package com.spokenmargins.data.library

import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.bridge.SwiftCoreException
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.LibraryListing
import com.spokenmargins.contracts.LibraryQuery
import com.spokenmargins.contracts.LibraryRepository
import com.spokenmargins.contracts.StoreChanges
import com.spokenmargins.contracts.TranscriptLine
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.shareIn
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * The iPhone app's Library, through the Swift core. The store is written by other pieces too (import, following,
 * Margins, the player), so the lists read again whenever [StoreChanges] moves.
 */
class SwiftLibraryRepository(
    private val downloads: EpisodeDownloads,
    scope: CoroutineScope,
    private val onDeletedForever: suspend (List<String>) -> Unit = {},
) : LibraryRepository {
    private fun <T : Any> watch(read: suspend () -> T): Flow<T> = StoreChanges.version.map {
        var value: T? = null
        while (value == null) {
            try {
                value = read()
            } catch (error: SwiftCoreException) {
                // Screens subscribe while the Library is still opening.
                if (error.code != "not_open") throw error
                delay(100)
            }
        }
        value
    }.distinctUntilChanged()

    private fun <T> Flow<T>.shared(scope: CoroutineScope) =
        shareIn(scope, SharingStarted.WhileSubscribed(5_000), replay = 1)

    override val items: Flow<List<LibraryItem>> =
        watch { query(LibraryQuery(listening = LibraryQuery.Listening.Everything)).items }.shared(scope)

    override val collections: Flow<List<ItemCollection>> =
        watch { SwiftCore.call<List<CollectionWire>>("library.collections").map { it.model() } }.shared(scope)

    override val trash: Flow<List<LibraryItem>> =
        watch { SwiftCore.call<List<LibraryItem>>("library.trashList") }.shared(scope)

    override fun item(id: String): Flow<LibraryItem?> = watch { Found(row(id)) }.map { it.item }

    private data class Found(val item: LibraryItem?)

    private suspend fun row(id: String): LibraryItem? =
        SwiftCore.call<JsonObject, JsonElement>("library.row", obj("id" to id))
            .takeUnless { it is JsonNull }
            ?.let { SwiftCore.json.decodeFromJsonElement(LibraryItem.serializer(), it) }

    override suspend fun query(query: LibraryQuery): LibraryListing = SwiftCore.call("library.query", query)

    override suspend fun search(query: String): List<LibraryItem> =
        query(LibraryQuery(query = query, listening = LibraryQuery.Listening.Everything)).items

    override suspend fun text(itemId: String): ItemText? =
        SwiftCore.call<JsonObject, JsonElement>("library.text", obj("itemId" to itemId))
            .takeUnless { it is JsonNull }
            ?.let { SwiftCore.json.decodeFromJsonElement(ItemText.serializer(), it) }

    override suspend fun transcript(itemId: String): List<TranscriptLine> =
        SwiftCore.call<JsonObject, List<TranscriptLine>>("library.transcript", obj("itemId" to itemId))

    /** The chapter rule is `map.chapters`, shared with Now Playing and Timeline. */
    override suspend fun chapters(itemId: String): List<Chapter> = try {
        SwiftCore.call<JsonObject, List<Chapter>>("map.chapters", obj("itemId" to itemId))
    } catch (error: SwiftCoreException) {
        if (error.code == "unknown_method") emptyList() else throw error
    }

    override suspend fun setFinished(itemId: String, finished: Boolean) =
        edit("library.setFinished", SetFinished(itemId, finished), SetFinished.serializer())

    override suspend fun moveToTrash(itemIds: List<String>) {
        itemIds.forEach { downloads.cancel(it) }
        edit("library.trash", Ids(itemIds), Ids.serializer())
    }

    override suspend fun restore(itemIds: List<String>) {
        edit("library.restore", Ids(itemIds), Ids.serializer())
        // Trashing stopped the work; the record still says it is coming down.
        downloads.resume()
    }

    override suspend fun deleteForever(itemIds: List<String>) {
        itemIds.forEach { downloads.cancel(it) }
        edit("library.deleteForever", Ids(itemIds), Ids.serializer())
        deletedForever(itemIds)
    }

    override suspend fun emptyTrash() {
        val ids = SwiftCore.call<Ids>("library.emptyTrash").ids
        ids.forEach { downloads.cancel(it) }
        edited()
        deletedForever(ids)
    }

    /** The items are already gone, so a failure to tidy up after them is logged, not reported as a failed delete. */
    private suspend fun deletedForever(ids: List<String>) {
        try {
            onDeletedForever(ids)
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (failure: Exception) {
            android.util.Log.w("Library", "Clean-up after a delete failed", failure)
        }
    }

    override suspend fun saveCollection(id: String?, name: String, itemIds: List<String>): ItemCollection =
        SwiftCore.call<CollectionWire, CollectionWire>("library.saveCollection", CollectionWire(id, name, itemIds))
            .model().also { edited() }

    override suspend fun setAssignment(collectionId: String, itemId: String?) {
        SwiftCore.call<Assignment, CollectionWire>("library.setAssignment", Assignment(collectionId, itemId))
        edited()
    }

    override suspend fun deleteCollection(id: String) {
        SwiftCore.call<JsonObject, JsonObject>("library.deleteCollection", obj("id" to id))
        edited()
    }

    override suspend fun download(itemId: String) {
        downloads.start(itemId, userInitiated = true)
        edited()
    }

    override suspend fun removeDownload(itemId: String) {
        downloads.remove(itemId)
        edited()
    }

    private suspend fun <T> edit(method: String, input: T, serializer: KSerializer<T>) {
        SwiftCore.call(method, input, serializer, JsonObject.serializer())
        edited()
    }

    private fun edited() = StoreChanges.changed()

    @Serializable private data class SetFinished(val itemId: String, val finished: Boolean)
    @Serializable private data class Ids(val ids: List<String>)
    @Serializable private data class Assignment(val id: String, val itemId: String?)
    @Serializable private data class CollectionWire(
        val id: String? = null, val name: String, val itemIds: List<String>, val assignmentItemId: String? = null,
    ) {
        fun model() = ItemCollection(id!!, name, itemIds, assignmentItemId)
    }
}

internal fun obj(vararg fields: Pair<String, String>) =
    JsonObject(fields.associate { it.first to JsonPrimitive(it.second) })
