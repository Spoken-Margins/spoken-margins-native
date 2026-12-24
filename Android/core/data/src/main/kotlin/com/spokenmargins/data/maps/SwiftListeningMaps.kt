package com.spokenmargins.data.maps

import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.bridge.SwiftCoreException
import com.spokenmargins.contracts.ItemOutline
import com.spokenmargins.contracts.ListeningMaps
import com.spokenmargins.contracts.MapRejected
import com.spokenmargins.contracts.SkimPlan
import com.spokenmargins.contracts.SleepPreview
import com.spokenmargins.contracts.SleepQuery
import com.spokenmargins.contracts.StoreChanges
import kotlinx.serialization.Serializable

@Serializable private data class ItemId(val itemId: String)
@Serializable private data class Paste(val itemId: String, val response: String)
@Serializable private data class Repair(val itemId: String, val response: String, val error: String)
@Serializable private data class SkimRequest(val itemId: String, val backward: Boolean, val positionMs: Long?, val charStart: Int?)
@Serializable private data class SkimReply(val plan: SkimPlan? = null)
@Serializable private data class Prompt(val prompt: String)

/** `map.*` in the Swift core. */
class SwiftListeningMaps : ListeningMaps {
    override suspend fun outline(itemId: String): ItemOutline = SwiftCore.call("map.outline", ItemId(itemId))
    override suspend fun build(itemId: String): ItemOutline =
        SwiftCore.call<ItemId, ItemOutline>("map.build", ItemId(itemId)).also { StoreChanges.changed() }

    override suspend fun paste(itemId: String, response: String): ItemOutline = try {
        SwiftCore.call<Paste, ItemOutline>("map.paste", Paste(itemId, response)).also { StoreChanges.changed() }
    } catch (error: SwiftCoreException) {
        if (error.code == "bad_map") throw MapRejected(error.message.orEmpty()) else throw error
    }

    override suspend fun prompt(itemId: String): String = SwiftCore.call<ItemId, Prompt>("map.prompt", ItemId(itemId)).prompt
    override suspend fun repairPrompt(itemId: String, response: String, error: String): String =
        SwiftCore.call<Repair, Prompt>("map.repairPrompt", Repair(itemId, response, error)).prompt

    override suspend fun sleepPreview(query: SleepQuery): SleepPreview = SwiftCore.call("map.sleepPreview", query)

    override suspend fun skim(itemId: String, backward: Boolean, positionMs: Long?, charStart: Int?): SkimPlan? =
        SwiftCore.call<SkimRequest, SkimReply>("map.skim", SkimRequest(itemId, backward, positionMs, charStart)).plan
}
