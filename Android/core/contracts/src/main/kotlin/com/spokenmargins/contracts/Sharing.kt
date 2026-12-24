package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.Serializable

/** One Margin inside a packet that hasn't been accepted yet. */
@Serializable
data class PreviewMargin(
    val text: String,
    val audioPath: String? = null,
    val durationMs: Long? = null,
    val mediaTimeMs: Long? = null,
    val quote: String? = null,
)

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
    val canonicalURL: String? = null,
    /** What accepting needs: "nothing", "embedded", "podcast", "article", "ownCopy" or "map". */
    val needs: String = "nothing",
    /** Set when these Margins are already in the Library. */
    val alreadyInItemId: String? = null,
    val chapterCount: Int = 0,
    /** Adding a shared map would replace one the listener has. */
    val replacesMap: Boolean = false,
    val margins: List<PreviewMargin> = emptyList(),
)

@Serializable
data class FriendLayer(
    val id: String,
    val itemId: String,
    val senderName: String? = null,
    val receivedAt: String,
    val marginCount: Int,
    val unheardCount: Int = 0,
    val itemTitle: String = "",
    /** The listener's own Margins that came back in this file. */
    val ownCopies: Int = 0,
    /** The page that takes a report of the link these arrived through. */
    val reportURL: String? = null,
    val canHide: Boolean = false,
    /** A sentence when the listener's copy may not be the one the Margins were made on. */
    val problem: String? = null,
)

/** A friend's Margin, with where it sits in the listener's copy in words. */
@Serializable
data class FriendMargin(
    val id: String,
    val text: String,
    val audioPath: String? = null,
    val durationMs: Long? = null,
    val mediaTimeMs: Long? = null,
    val charStart: Int? = null,
    val charEnd: Int? = null,
    val quote: String? = null,
    val placement: String = "",
    val heard: Boolean = false,
)

@Serializable
data class HiddenSender(val senderId: String, val name: String)

/** One of the listener's own Margins that could go in a packet. */
@Serializable
data class ShareableMargin(
    val id: String,
    val text: String,
    val audioPath: String? = null,
    val mediaTimeMs: Long? = null,
    val charStart: Int? = null,
    val quote: String? = null,
    /** Whether it starts ticked. */
    val included: Boolean = true,
)

@Serializable
data class ShareInfo(
    val itemTitle: String,
    val margins: List<ShareableMargin>,
    /** The item has no link, so its text can go in the file if the listener has the right to share it. */
    val canIncludeText: Boolean = false,
)

data class ShareChoice(val id: String, val text: String? = null, val sendVoice: Boolean = true)

data class ShareRequest(
    val itemId: String,
    val margins: List<ShareChoice>,
    val senderName: String? = null,
    val includeText: Boolean = false,
)

@Serializable
data class SharedFile(
    val path: String,
    val marginCount: Int,
    /** A sentence about Margins that had to be left out. */
    val omission: String? = null,
    val includesText: Boolean = false,
)

/** A shared Listening Map, added. [message] says how many chapters were found. */
@Serializable
data class AddedMap(val itemId: String, val message: String)

/** A failure with a sentence the listener can read. [code] is stable; "needs_item" means they must pick their copy. */
class SharingException(val code: String, message: String) : Exception(message)

interface SharingRepository {
    val layers: Flow<List<FriendLayer>>
    val hiddenSenders: Flow<List<HiddenSender>>

    /** [path] may be a file, a `content:` address or a share link. The preview's path is a private copy. */
    suspend fun preview(path: String): PacketPreview

    /** Fetches and opens a sealed link. The key in the `#` part never leaves the phone. Returns the packet's path. */
    suspend fun openLink(url: String): String

    /** Adds the item if needed, places the Margins and returns the layer. [itemId] is the listener's own copy. */
    suspend fun accept(path: String, itemId: String? = null): FriendLayer
    /** Puts a shared Listening Map (a preview whose `needs` is "map") on the listener's copy. No Margins are made. */
    suspend fun acceptMap(path: String, itemId: String? = null): AddedMap
    suspend fun removeLayer(id: String)
    suspend fun layerMargins(layerId: String): List<FriendMargin>
    suspend fun hideSender(layerId: String)
    suspend fun unhideSender(senderId: String)

    suspend fun shareInfo(itemId: String): ShareInfo

    /** Writes a packet that every shipped iPhone build imports, and returns its path for the share sheet. */
    suspend fun export(itemId: String, marginIds: List<String>, senderName: String?): String
    suspend fun export(request: ShareRequest): SharedFile

    /** A `.zip` of every item's own Margins. Returns its path, or null when there are none. */
    suspend fun backup(): String?

    /** Adds every packet in a backup `.zip` and returns a summary sentence. */
    suspend fun restore(path: String): String

    /** False until the server accepts attested Android installs. */
    val canCreateLinks: Boolean
    suspend fun createLink(itemId: String, marginIds: List<String>, senderName: String?): String
}
