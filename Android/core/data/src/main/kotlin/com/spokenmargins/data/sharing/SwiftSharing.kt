package com.spokenmargins.data.sharing

import android.content.Context
import android.media.MediaMetadataRetriever
import android.net.Uri
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.bridge.SwiftCoreException
import com.spokenmargins.contracts.AddedMap
import com.spokenmargins.contracts.FriendLayer
import com.spokenmargins.contracts.FriendMargin
import com.spokenmargins.contracts.HiddenSender
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import com.spokenmargins.contracts.PacketPreview
import com.spokenmargins.contracts.ShareChoice
import com.spokenmargins.contracts.ShareInfo
import com.spokenmargins.contracts.ShareRequest
import com.spokenmargins.contracts.SharedFile
import com.spokenmargins.contracts.SharingException
import com.spokenmargins.contracts.SharingRepository
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.io.File
import java.util.UUID
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.abs

/** A new one of these gets its own folder of private copies, cleared of the last run's. */
private const val INCOMING = "sharing-incoming"

/** An encoder pads by a few frames; more than this means the copy lost or gained audio. */
private const val SHRUNK_DRIFT_MS = 500L

/**
 * Packets, friends' Margins and backups through the Swift core. [importer] fetches an article a friend's file names.
 * [fetch] gets a sealed link's bytes; [durationOf] reads a recording's length.
 */
class SwiftSharing(
    private val context: Context,
    private val importer: Importer,
    private val fetch: SealedFetch = OkHttpSealedFetch(),
    private val durationOf: (String) -> Long? = ::mediaDurationMs,
    private val shrinker: VoiceShrinker = defaultShrinker(context),
) : SharingRepository {
    // Read on each new collector and after any write to the Library, by this class or another.
    override val layers: Flow<List<FriendLayer>> = StoreChanges.version.map { core { SwiftCore.call("sharing.layers") } }
    override val hiddenSenders: Flow<List<HiddenSender>> = StoreChanges.version.map { core { SwiftCore.call("sharing.hidden") } }

    override suspend fun preview(path: String): PacketPreview {
        val file = localCopy(path)
        val extract = File(file.parentFile, "assets")
        return core { SwiftCore.call<Read, PacketPreview>("sharing.preview", Read(file.path, extract.path)) }
    }

    override suspend fun openLink(url: String): String = withContext(Dispatchers.IO) {
        val parsed: Parsed = core { SwiftCore.call("sharelinks.parse", Url(url)) }
        val folder = newFolder()
        val body = File(folder, "sealed")
        val status = fetch.get(parsed.packetURL, parsed.maximumBytes, body)
        val opened: Opened = core { SwiftCore.call("sharelinks.unseal", Unseal(url, status, body.path, folder.path)) }
        body.delete()
        // Kept beside the file, so the Margins can be reported through their link once they're in.
        File("${opened.path}.link").writeText(opened.linkId)
        opened.path
    }

    override suspend fun accept(path: String, itemId: String?): FriendLayer {
        val preview = preview(path)
        var item = itemId
        if (item == null && preview.alreadyInItemId == null) {
            item = when (preview.needs) {
                "article" -> fetchArticle(preview)
                "ownCopy" -> throw SharingException(
                    "needs_item",
                    "This file doesn't include \u201C${preview.itemTitle}\u201D. Add your copy to the Library, then choose it here.",
                )
                else -> null
            }
        }
        val link = File("${preview.path}.link").takeIf { it.exists() }?.readText()
        val layer: FriendLayer = core { SwiftCore.call("sharing.accept", Accept(preview.path, item, link)) }
        StoreChanges.changed()
        return layer
    }

    override suspend fun acceptMap(path: String, itemId: String?): AddedMap {
        val preview = preview(path)
        val item = itemId ?: preview.matchingItemId ?: preview.canonicalURL?.let { fetchArticle(preview) }
        val added: AddedMap = core { SwiftCore.call("sharing.acceptMap", AcceptMap(preview.path, item)) }
        StoreChanges.changed()
        return added
    }

    private suspend fun fetchArticle(preview: PacketPreview): String {
        val url = preview.canonicalURL ?: throw SharingException("needs_item", "Add your copy to the Library, then choose it here.")
        return when (val result = importer.import(ImportRequest.Link(url))) {
            is ImportResult.Added -> result.itemId
            is ImportResult.Failed -> throw SharingException("needs_item", "${result.message} You can add it yourself, then choose it here.")
            else -> throw SharingException("needs_item", "That link isn't an article. Add your copy, then choose it here.")
        }
    }

    override suspend fun removeLayer(id: String) = change("sharing.remove", Layer(id))
    override suspend fun hideSender(layerId: String) = change("sharing.hide", Layer(layerId))
    override suspend fun unhideSender(senderId: String) = change("sharing.unhide", Sender(senderId))

    private suspend inline fun <reified I> change(method: String, input: I) {
        core { SwiftCore.call<I, Map<String, String>>(method, input) }
        StoreChanges.changed()
    }

    override suspend fun layerMargins(layerId: String): List<FriendMargin> = core { SwiftCore.call("sharing.margins", Layer(layerId)) }
    override suspend fun shareInfo(itemId: String): ShareInfo = core { SwiftCore.call("sharing.shareable", Item(itemId)) }

    override suspend fun export(itemId: String, marginIds: List<String>, senderName: String?): String =
        export(ShareRequest(itemId, marginIds.map { ShareChoice(it) }, senderName)).path

    override suspend fun export(request: ShareRequest): SharedFile = export(request, record = true)

    private suspend fun export(request: ShareRequest, record: Boolean): SharedFile {
        val paths = shareInfo(request.itemId).margins.associate { it.id to it.audioPath }
        val work = File(context.cacheDir, "sharing-voices/${UUID.randomUUID()}")
        val choices = request.margins.map { choice ->
            val recording = paths[choice.id]?.takeIf { choice.sendVoice }?.let(::File)
            val smaller = recording?.let { shrunkCopy(it, File(work, "${UUID.randomUUID()}.m4a"), shrinker, durationOf) }
            val duration = withContext(Dispatchers.IO) { (smaller ?: recording)?.let { durationOf(it.path) } }
            Choice(choice.id, choice.text, choice.sendVoice, duration, smaller?.path)
        }
        val file: SharedFile = core { SwiftCore.call("sharing.export", Export(request.itemId, choices, request.senderName, request.includeText, record)) }
        work.deleteRecursively()
        // Sending marks the Margins as shared.
        if (record) StoreChanges.changed()
        return file
    }

    override suspend fun backup(): String? {
        val items: List<String> = core { SwiftCore.call("sharing.itemsWithMargins") }
        if (items.isEmpty()) return null
        val packets = items.map { id ->
            val choices = shareInfo(id).margins.map { ShareChoice(it.id) }
            export(ShareRequest(id, choices, includeText = true), record = false)
        }
        return withContext(Dispatchers.IO) {
            val zip = File(context.filesDir, "SpokenMargins/SharedPackages/Spoken-Margins-backup.zip")
            ZipOutputStream(zip.outputStream()).use { out ->
                for (packet in packets) {
                    val file = File(packet.path)
                    out.putNextEntry(ZipEntry(file.name))
                    file.inputStream().use { it.copyTo(out) }
                    out.closeEntry()
                    file.delete()
                }
            }
            zip.path
        }
    }

    override suspend fun restore(path: String): String {
        val zip = localCopy(path, "backup.zip")
        val packets: List<Restored> = core { SwiftCore.call("sharing.backupPackets", Read(zip.path, File(zip.parentFile, "packets").path)) }
        val outcomes = packets.map { packet ->
            try {
                val preview = preview(packet.path)
                when {
                    preview.needs == "ownCopy" || preview.needs == "map" -> Outcome("needsReview")
                    preview.alreadyInItemId != null -> Outcome("alreadyIn")
                    else -> Outcome("added", count = accept(preview.path).let { it.marginCount + it.ownCopies })
                }
            } catch (error: SharingException) {
                Outcome("failed", title = packet.name, reason = error.message)
            }
        }
        return core { SwiftCore.call("sharing.restoreSummary", Outcomes(outcomes)) }
    }

    override val canCreateLinks = false
    override suspend fun createLink(itemId: String, marginIds: List<String>, senderName: String?): String =
        throw SharingException("links_off", "Android can't make links yet. Send the Margins as a file.")

    /** A private copy of a file, a `content:` address or a link's packet, since a sender's grant can lapse. */
    private suspend fun localCopy(path: String, name: String = "packet.spokenmargins"): File {
        val trimmed = path.trim()
        if (trimmed.startsWith("https://", ignoreCase = true)) return File(openLink(trimmed))
        return withContext(Dispatchers.IO) {
            val own = File(trimmed)
            // Already one of ours: preview and accept are called on the same copy.
            if (own.path.startsWith(File(context.cacheDir, INCOMING).path)) return@withContext own
            val copy = File(newFolder(), name)
            try {
                val input = if (trimmed.startsWith("content:") || trimmed.startsWith("file:")) {
                    context.contentResolver.openInputStream(Uri.parse(trimmed))
                } else {
                    own.inputStream()
                }
                requireNotNull(input).use { from -> copy.outputStream().use { from.copyTo(it) } }
            } catch (error: Exception) {
                throw SharingException("fileDamaged", "This file couldn't be opened. Ask your friend to send it again.")
            }
            copy
        }
    }

    private fun newFolder() = File(context.cacheDir, "$INCOMING/${UUID.randomUUID()}").apply { mkdirs() }

    private suspend inline fun <T> core(call: () -> T): T = try {
        call()
    } catch (error: SwiftCoreException) {
        throw SharingException(error.code, error.message ?: "Something went wrong. Nothing was changed.")
    }

    @Serializable private data class Read(val path: String, val extractTo: String)
    @Serializable private data class Accept(val path: String, val itemId: String?, val shareLinkId: String?)
    @Serializable private data class Layer(val layerId: String)
    @Serializable private data class Sender(val senderId: String)
    @Serializable private data class Item(val itemId: String)
    @Serializable private data class Url(val url: String)
    @Serializable private data class Parsed(val linkId: String, val packetURL: String, val maximumBytes: Int)
    @Serializable private data class Unseal(val url: String, val status: Int, val bodyPath: String, val extractTo: String)
    @Serializable private data class Opened(val path: String, val linkId: String)
    @Serializable private data class Choice(val id: String, val text: String?, val sendVoice: Boolean, val durationMs: Long?, val sendPath: String?)
    @Serializable private data class AcceptMap(val path: String, val itemId: String?)
    @Serializable private data class Export(val itemId: String, val margins: List<Choice>, val senderName: String?, val includeText: Boolean, val record: Boolean)
    @Serializable private data class Restored(val path: String, val name: String)
    @Serializable private data class Outcome(val kind: String, val count: Int? = null, val title: String? = null, val reason: String? = null)
    @Serializable private data class Outcomes(val outcomes: List<Outcome>)
}

/** A smaller copy to send, or null to send the recording: sharing never fails because of this step. */
internal suspend fun shrunkCopy(recording: File, destination: File, shrinker: VoiceShrinker, durationOf: (String) -> Long?): File? {
    destination.parentFile?.mkdirs()
    val made = try {
        shrinker.shrink(recording, destination)
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        false
    }
    return withContext(Dispatchers.IO) {
        if (!made || destination.length() !in 1 until recording.length()) return@withContext null
        val before = durationOf(recording.path) ?: return@withContext null
        val after = durationOf(destination.path) ?: return@withContext null
        destination.takeIf { abs(after - before) <= SHRUNK_DRIFT_MS }
    }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
private fun defaultShrinker(context: Context): VoiceShrinker = Media3VoiceShrinker(context)

internal fun mediaDurationMs(path: String): Long? = runCatching {
    MediaMetadataRetriever().use { retriever ->
        retriever.setDataSource(path)
        retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLong()
    }
}.getOrNull()
