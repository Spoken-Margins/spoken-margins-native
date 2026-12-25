package com.spokenmargins.data.library

import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.ListeningPlace
import com.spokenmargins.contracts.ListeningPlaces
import com.spokenmargins.contracts.ListeningSession
import com.spokenmargins.contracts.StoreChanges
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import java.util.concurrent.ConcurrentHashMap

/** Saved places in the iPhone app's session records. */
class SwiftListeningPlaces : ListeningPlaces {
    @Serializable
    private data class Save(
        val itemId: String,
        val sessionId: String?,
        val mediaTimeMs: Long?,
        val charStart: Int?,
        val durationMs: Long?,
        val speed: Float?,
        val ended: Boolean,
    )

    /** What the Library last showed, so a place saved every few seconds redraws it only when the row would change. */
    private val shown = ConcurrentHashMap<String, Pair<Int, Boolean>>()

    override suspend fun place(itemId: String): ListeningPlace =
        SwiftCore.call<JsonObject, ListeningPlace>("listening.place", obj("itemId" to itemId))

    override suspend fun save(
        itemId: String, sessionId: String?, mediaTimeMs: Long?, charStart: Int?, durationMs: Long?, speed: Float?, ended: Boolean,
    ): ListeningPlace = SwiftCore.call<Save, ListeningPlace>(
        "listening.save", Save(itemId, sessionId, mediaTimeMs, charStart, durationMs, speed, ended),
    ).also {
        val now = it.percent to it.finished
        if (shown.put(itemId, now) != now) StoreChanges.changed()
    }

    override suspend fun sessions(itemId: String): List<ListeningSession> =
        SwiftCore.call<JsonObject, List<ListeningSession>>("listening.sessions", obj("itemId" to itemId))
}
