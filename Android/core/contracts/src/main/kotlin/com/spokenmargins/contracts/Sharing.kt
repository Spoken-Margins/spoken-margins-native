package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.Serializable

/** A packet someone sent, before the listener accepts it. */
@Serializable
data class PacketPreview(
    val path: String,
    val senderName: String? = null,
    val itemTitle: String,
    val showTitle: String? = null,
    val marginCount: Int,
    val spokenCount: Int = 0,
    /** Set when the listener's Library already holds the item. */
    val matchingItemId: String? = null,
    /** Set when the item can be fetched and played. */
    val playableURL: String? = null,
)

@Serializable
data class FriendLayer(
    val id: String,
    val itemId: String,
    val senderName: String? = null,
    val receivedAt: String,
    val marginCount: Int,
    val unheardCount: Int = 0,
)

interface SharingRepository {
    val layers: Flow<List<FriendLayer>>

    suspend fun preview(path: String): PacketPreview

    /** Fetches and opens a sealed link. The key in the `#` part never leaves the phone. Returns the packet's path. */
    suspend fun openLink(url: String): String

    /** Adds the item if needed, places the Margins and returns the layer. */
    suspend fun accept(path: String): FriendLayer
    suspend fun removeLayer(id: String)

    /** Writes a packet that every shipped iPhone build imports, and returns its path for the share sheet. */
    suspend fun export(itemId: String, marginIds: List<String>, senderName: String?): String

    /** False until the server accepts attested Android installs. */
    val canCreateLinks: Boolean
    suspend fun createLink(itemId: String, marginIds: List<String>, senderName: String?): String
}
