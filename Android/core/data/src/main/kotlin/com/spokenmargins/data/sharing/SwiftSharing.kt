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
import com.spokenmargins.contracts.LinkArrival
import com.spokenmargins.contracts.LinkConsent
import com.spokenmargins.contracts.MadeLink
import com.spokenmargins.contracts.SentLink
import com.spokenmargins.contracts.Importer
import com.spokenmargins.contracts.PacketPreview
import com.spokenmargins.contracts.ShareChoice
import com.spokenmargins.contracts.ShareInfo
import com.spokenmargins.contracts.ShareRequest
import com.spokenmargins.contracts.ShareableMargin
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
import java.io.IOException
import java.util.TimeZone
import java.util.UUID
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.abs

/** A new one of these gets its own folder of private copies, cleared of the last run's. */
private const val INCOMING = "sharing-incoming"
private const val KEPT_MS = 24 * 60 * 60 * 1000L
private const val PACKET_MARGINS = 50
private const val ADD_COPY = "Add your own copy of it, then restore this backup again."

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
    /** Null when the app is built without a Google Cloud project: then it can't make links. */
    private val senderCheck: SenderCheck? = null,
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
        val item = itemId ?: if (preview.alreadyInItemId == null) itemFor(preview) else null
        val link = File("${preview.path}.link").takeIf { it.exists() }?.readText()
        val layer: FriendLayer = core { SwiftCore.call("sharing.accept", Accept(preview.path, item, link)) }
        StoreChanges.changed()
        return layer
    }

    /** The item to put a packet on when the core can't find or add it alone: an article is fetched here. */
    private suspend fun itemFor(preview: PacketPreview): String? = when (preview.needs) {
        "article" -> fetchArticle(preview)
        "ownCopy" -> throw SharingException(
            "needs_item",
            "This file doesn't include \u201C${preview.itemTitle}\u201D. Add your copy to the Library, then choose it here.",
        )
        else -> null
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

    /** [record] marks the Margins as shared; [shrink] sends smaller copies of the voices. A backup does neither. */
    private suspend fun export(request: ShareRequest, record: Boolean, shrink: Boolean = record, isBackup: Boolean = false): SharedFile {
        val file: SharedFile = withExport(request, record, shrink) { core { SwiftCore.call("sharing.export", it.copy(isBackup = isBackup)) } }
        // Sending marks the Margins as shared.
        if (record) StoreChanges.changed()
        return file
    }

    /** What the core needs to write a packet. The smaller voice copies last until [use] returns. */
    private suspend fun <T> withExport(request: ShareRequest, record: Boolean, shrink: Boolean, use: suspend (Export) -> T): T {
        val paths = shareInfo(request.itemId).margins.associate { it.id to it.audioPath }
        // Packets and backups already handed to another app.
        prune(File(context.filesDir, "SpokenMargins/SharedPackages"))
        val work = File(context.cacheDir, "sharing-voices/${UUID.randomUUID()}")
        try {
            val choices = request.margins.map { choice ->
                // A recording that has gone is left behind, and its words still go.
                val recording = paths[choice.id]?.takeIf { choice.sendVoice }?.let(::File)?.takeIf { it.isFile }
                val smaller = recording?.takeIf { shrink }?.let { shrunkCopy(it, File(work, "${UUID.randomUUID()}.m4a"), shrinker, durationOf) }
                val duration = withContext(Dispatchers.IO) { (smaller ?: recording)?.let { durationOf(it.path) } }
                Choice(choice.id, choice.text, recording != null, duration, smaller?.path)
            }
            return use(Export(request.itemId, choices, request.senderName, request.includeText, record))
        } finally {
            work.deleteRecursively()
        }
    }

    /**
     * Every Margin that can be written to a packet, originals and all. Anything left out is named in a note beside the
     * file ([backupNote]); one bad Margin never costs the others.
     */
    override suspend fun backup(): String? {
        val found: Backable = core { SwiftCore.call("sharing.itemsWithMargins") }
        val packets = mutableListOf<SharedFile>()
        val notes = mutableListOf<String>()
        var missing = 0
        for (item in found.items) {
            try {
                val margins = shareInfo(item.id).margins
                missing += margins.count { margin -> margin.audioPath?.let { !File(it).isFile } == true }
                // A packet holds at most this many Margins.
                for (group in margins.chunked(PACKET_MARGINS)) packets += backupPackets(item, group, notes)
            } catch (error: SharingException) {
                notes += "\u201C${item.title}\u201D couldn\u2019t be backed up. ${error.message}"
            }
        }
        if (missing == 1) notes += "1 recording couldn\u2019t be found, so only its words could go."
        if (missing > 1) notes += "$missing recordings couldn\u2019t be found, so only their words could go."
        if (found.noPlace == 1) notes += "1 Margin with no place isn\u2019t in the backup."
        if (found.noPlace > 1) notes += "${found.noPlace} Margins with no place aren\u2019t in the backup."
        if (found.deleted == 1) notes += "1 Margin on a deleted item isn\u2019t in the backup."
        if (found.deleted > 1) notes += "${found.deleted} Margins on deleted items aren\u2019t in the backup."
        if (packets.isEmpty()) {
            if (notes.isEmpty()) return null
            throw SharingException("backup", "Nothing could be backed up. " + notes.joinToString(" "))
        }
        return withContext(Dispatchers.IO) { zip(packets, notes) }
    }

    /** One packet for [margins]; if that fails, one each, so only what's really broken is left out. */
    private suspend fun backupPackets(item: BackedUp, margins: List<ShareableMargin>, notes: MutableList<String>): List<SharedFile> {
        suspend fun write(some: List<ShareableMargin>, voice: Boolean) =
            export(ShareRequest(item.id, some.map { ShareChoice(it.id, sendVoice = voice) }, includeText = true), record = false, isBackup = true)
        suspend fun tried(some: List<ShareableMargin>, voice: Boolean): SharedFile? = try {
            write(some, voice)
        } catch (error: SharingException) {
            null
        }
        val whole = tried(margins, voice = true)
        if (whole != null) {
            whole.omission?.let { notes += "\u201C${item.title}\u201D: $it" }
            return listOf(whole)
        }
        return margins.mapNotNull { margin ->
            tried(listOf(margin), voice = true)?.also { file -> file.omission?.let { notes += "\u201C${item.title}\u201D: $it" } }
                ?: tried(listOf(margin), voice = false)?.also {
                    notes += "A recording on \u201C${item.title}\u201D couldn\u2019t be packed, so only its words are in the backup."
                }
                ?: null.also { notes += "A Margin on \u201C${item.title}\u201D couldn\u2019t be backed up." }
        }
    }

    private fun zip(packets: List<SharedFile>, notes: List<String>): String {
        val zip = File(File(packets.first().path).parentFile, "Spoken-Margins-backup.zip")
        try {
            ZipOutputStream(zip.outputStream()).use { out ->
                for (packet in packets) {
                    val file = File(packet.path)
                    out.putNextEntry(ZipEntry(file.name))
                    file.inputStream().use { it.copyTo(out) }
                    out.closeEntry()
                }
            }
        } catch (error: IOException) {
            zip.delete()
            throw SharingException("backup", "The backup couldn\u2019t be written. Check that the phone has free space.")
        }
        // The packets are copies made for this zip; the recordings stay where they are.
        packets.forEach { File(it.path).delete() }
        val note = File(backupNote(zip.path))
        if (notes.isEmpty()) note.delete() else note.writeText(notes.distinct().joinToString(" "))
        return zip.path
    }

    override suspend fun restore(path: String): String {
        val zip = localCopy(path, "backup.zip")
        val packets: List<Restored> = core { SwiftCore.call("sharing.backupPackets", Read(zip.path, File(zip.parentFile, "packets").path)) }
        val outcomes = packets.map { packet ->
            var title = packet.name
            try {
                val preview = preview(packet.path)
                title = preview.itemTitle
                when {
                    preview.needs == "map" -> Outcome("failed", title = title, reason = "It\u2019s a Listening Map. Open its file on its own.")
                    preview.needs == "ownCopy" && preview.alreadyInItemId == null -> Outcome("failed", title = title, reason = ADD_COPY)
                    // A backup's own packets carry no name, as the web's don't. A named one in it is a friend's.
                    preview.senderName == null -> restoreOwn(preview)
                    preview.alreadyInItemId != null -> Outcome("alreadyIn", itemId = preview.alreadyInItemId)
                    else -> accept(preview.path).let { Outcome("added", itemId = it.itemId, count = it.marginCount + it.ownCopies) }
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: SharingException) {
                Outcome("failed", title = title, reason = if (error.code == "needs_item") ADD_COPY else error.message)
            }
        }
        return core { SwiftCore.call("sharing.restoreSummary", Outcomes(outcomes)) }
    }

    /** The listener's own Margins, back as their own (#7010). */
    private suspend fun restoreOwn(preview: PacketPreview): Outcome {
        val item = preview.alreadyInItemId ?: itemFor(preview)
        val put: PutBack = core { SwiftCore.call("sharing.restoreOwn", Accept(preview.path, item, null)) }
        StoreChanges.changed()
        return if (put.added > 0) Outcome("added", itemId = put.itemId, count = put.added) else Outcome("alreadyIn", itemId = put.itemId)
    }

    override val canCreateLinks get() = senderCheck != null
    override suspend fun linkConsent(): LinkConsent = core { SwiftCore.call("links.consent") }
    override suspend fun agreeToLinks() { core { SwiftCore.call<Map<String, String>>("links.agree") } }

    override suspend fun createLink(request: ShareRequest): MadeLink {
        val check = senderCheck ?: throw SharingException("links_off", "This app can't make links. Send the Margins as a file.")
        // Nothing is made or asked of anyone before the listener agrees.
        if (!linkConsent().agreed) throw SharingException("consent", "Agree to how share links work first.")
        // The permit first, so a refusal makes no file and marks nothing shared.
        val answer = check.ask()
        val standing: Standing = core { SwiftCore.call("links.standing", Answer(answer.status, answer.body)) }
        val permit = standing.permit
            ?: throw SharingException("links", listOfNotNull(standing.notice, standing.message).joinToString(". "))
        val made: Made = withExport(request, record = false, shrink = true) {
            core { SwiftCore.call("links.make", Make(it, permit)) }
        }
        StoreChanges.changed()
        val url = made.url ?: throw SharingException("links", made.message ?: "Links aren't available right now.")
        return MadeLink(url, made.packetPath.takeIf { made.attachFile }, standing.notice)
    }

    override suspend fun sentLinks(itemId: String, ask: Boolean): List<SentLink> =
        core { SwiftCore.call("links.sent", Sent(itemId, TimeZone.getDefault().id, ask)) }

    override suspend fun stopLink(id: String): String = core { SwiftCore.call<LinkId, Stopped>("links.stop", LinkId(id)) }.message

    override suspend fun collectAnswers(): LinkArrival {
        val arrival: LinkArrival = core { SwiftCore.call("links.collect") }
        if (arrival.message != null) StoreChanges.changed()
        return arrival
    }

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

    private fun newFolder(): File {
        prune(File(context.cacheDir, INCOMING))
        return File(context.cacheDir, "$INCOMING/${UUID.randomUUID()}").apply { mkdirs() }
    }

    private suspend inline fun <T> core(call: () -> T): T = try {
        call()
    } catch (error: SwiftCoreException) {
        throw SharingException(error.code, error.message ?: "Something went wrong. Nothing was changed.")
    }

    @Serializable private data class Answer(val status: Int, val body: String)
    @Serializable private data class Standing(val permit: String? = null, val message: String? = null, val notice: String? = null)
    @Serializable private data class Make(val export: Export, val permit: String)
    @Serializable private data class Made(val url: String? = null, val message: String? = null, val attachFile: Boolean, val packetPath: String? = null)
    @Serializable private data class Sent(val itemId: String, val timeZone: String, val ask: Boolean)
    @Serializable private data class LinkId(val id: String)
    @Serializable private data class Stopped(val stopped: Boolean, val message: String)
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
    @Serializable private data class Export(val itemId: String, val margins: List<Choice>, val senderName: String?, val includeText: Boolean, val record: Boolean, val isBackup: Boolean = false)
    @Serializable private data class BackedUp(val id: String, val title: String)
    @Serializable private data class Backable(val items: List<BackedUp>, val noPlace: Int, val deleted: Int)
    @Serializable private data class Restored(val path: String, val name: String)
    @Serializable private data class PutBack(val itemId: String, val added: Int, val kept: Int)
    @Serializable private data class Outcome(val kind: String, val itemId: String? = null, val count: Int? = null, val title: String? = null, val reason: String? = null)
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

/** Where a backup says what it left out; absent when it holds everything. */
fun backupNote(zipPath: String) = "$zipPath.note"

/** Removes this module's own copies once nothing can still be reading them. */
private fun prune(folder: File, now: Long = System.currentTimeMillis()) {
    folder.listFiles()?.filter { now - it.lastModified() > KEPT_MS }?.forEach { it.deleteRecursively() }
}

internal fun mediaDurationMs(path: String): Long? = runCatching {
    MediaMetadataRetriever().use { retriever ->
        retriever.setDataSource(path)
        retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLong()
    }
}.getOrNull()
