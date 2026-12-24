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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.flow.shareIn
import kotlinx.coroutines.flow.update
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.File

/**
 * The iPhone app's Library, through the Swift core. The store is written by other pieces too (import, following,
 * Margins, the player), so the lists watch the database file rather than wait to be told.
 */
class SwiftLibraryRepository(
    private val filesDir: File,
    private val downloads: EpisodeDownloads,
    scope: CoroutineScope,
    private val pollMillis: Long = 1_000,
) : LibraryRepository {
    private val edits = MutableStateFlow(0)

    /** Ticks when the database or the artwork file changes, and after each edit made here. */
    private val changes: Flow<Unit> = combine(
        flow {
            while (true) {
                emit(stamp())
                delay(pollMillis)
            }
        }.distinctUntilChanged(),
        edits,
    ) { _, _ -> }.flowOn(Dispatchers.IO)

    private fun stamp(): List<Long> = listOf("library.sqlite", "library.sqlite-wal", "item-artwork.json")
        .map { File(filesDir, it) }
        .flatMap { listOf(it.lastModified(), it.length()) }

    private fun <T : Any> watch(read: suspend () -> T): Flow<T> = changes.mapNotNull {
        try {
            read()
        } catch (error: SwiftCoreException) {
            // Before core.open there is nothing to show yet; the file appearing brings the next tick.
            if (error.code == "not_open") null else throw error
        }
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

    override suspend fun restore(itemIds: List<String>) = edit("library.restore", Ids(itemIds), Ids.serializer())

    override suspend fun deleteForever(itemIds: List<String>) {
        itemIds.forEach { downloads.cancel(it) }
        edit("library.deleteForever", Ids(itemIds), Ids.serializer())
    }

    override suspend fun emptyTrash() {
        SwiftCore.call<Ids>("library.emptyTrash").ids.forEach { downloads.cancel(it) }
        edited()
    }

    override suspend fun saveCollection(id: String?, name: String, itemIds: List<String>): ItemCollection =
        SwiftCore.call<CollectionWire, CollectionWire>("library.saveCollection", CollectionWire(id, name, itemIds))
            .model().also { edited() }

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

    private fun edited() = edits.update { it + 1 }

    @Serializable private data class SetFinished(val itemId: String, val finished: Boolean)
    @Serializable private data class Ids(val ids: List<String>)
    @Serializable private data class CollectionWire(val id: String? = null, val name: String, val itemIds: List<String>) {
        fun model() = ItemCollection(id!!, name, itemIds)
    }
}

internal fun obj(vararg fields: Pair<String, String>) =
    JsonObject(fields.associate { it.first to JsonPrimitive(it.second) })
