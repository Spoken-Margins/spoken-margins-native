package com.spokenmargins.data.notes

import android.app.Activity
import android.app.Application
import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.onStart
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable
import java.io.File
import java.util.UUID

/**
 * [NotesRepository] over the iPhone app's Swift rules. While the app is in front it writes new notes when the Library
 * changes and every minute, and [NotesWorker] does it from time to time when it isn't.
 */
class AndroidNotes(
    private val context: Context,
    private val secrets: SecretStore = KeystoreSecretStore(context),
    private val folderAccess: (String) -> NotesFolderAccess = { SafNotesFolder(context, Uri.parse(it)) },
) : NotesRepository {
    private val prefs = context.getSharedPreferences("notes", Context.MODE_PRIVATE)
    private val folderState = MutableStateFlow<List<NotesFolder>>(emptyList())
    private val connectionState = MutableStateFlow(currentConnections())
    override val folders = folderState.asStateFlow().onStart { runCatching { refreshFolders() } }
    override val connections = connectionState.asStateFlow()

    @Serializable private data class Empty(val unused: String = "")
    @Serializable private data class ItemId(val itemId: String)
    @Serializable private data class Id(val id: String)
    @Serializable private data class MarginId(val marginId: String)
    @Serializable private data class MarginFiles(val audioPath: String? = null, val markdownPath: String? = null)
    @Serializable private data class Text(val text: String)
    @Serializable private data class Token(val token: String)
    @Serializable private data class Words(val includeMarginWords: Boolean)
    @Serializable private data class Delivery(val id: String, val folder: String)
    @Serializable private data class Delivered(val message: String, val failed: Boolean)
    @Serializable private data class Sent(val sent: Int, val message: String, val failed: Boolean)
    @Serializable private data class Account(val userID: Int, val username: String? = null, val canSendNotes: Boolean)
    @Serializable private data class User(val key: String, val userID: Int)
    @Serializable private data class UserOnly(val userID: Int)
    @Serializable private data class Doi(val userID: Int, val itemId: String, val doi: String)
    @Serializable private data class Accepted(val accepted: Boolean)
    @Serializable private data class Transcript(val path: String, val name: String)
    @Serializable private data class PlanRequest(val itemId: String, val chosenPath: String? = null, val chosenKind: String? = null)
    @Serializable private data class Locate(val itemId: String, val pages: List<PdfPageText>, val chosen: Boolean)
    @Serializable private data class Word(val itemId: String, val source: String, val marginIds: List<String>, val author: String, val destination: String)
    @Serializable private data class Written(val count: Int)
    @Serializable private data class Prompt(val text: String)

    override suspend fun exportChoices(itemId: String): ExportChoices = SwiftCore.call("notes.export.choices", ItemId(itemId))
    override suspend fun export(options: ExportOptions): ExportedText = SwiftCore.call("notes.export.session", options)
    override suspend fun exportAll(): ExportedText = SwiftCore.call("notes.export.all", Empty())

    override suspend fun exportMargin(marginId: String): List<WrittenFile> {
        val files: MarginFiles = SwiftCore.call("notes.export.margin", MarginId(marginId))
        return listOfNotNull(
            files.audioPath?.let { written(File(it), "audio/*") },
            files.markdownPath?.let { written(File(it), "text/markdown") },
        )
    }

    override suspend fun shareableFile(file: ExportedText): WrittenFile = withContext(Dispatchers.IO) {
        val target = File(freshFolder("share"), file.fileName.replace('/', '-'))
        target.writeText(file.text)
        val type = if (file.fileName.endsWith(".json")) "application/json" else "text/markdown"
        written(target, type)
    }

    private fun written(file: File, type: String, comments: Int = 0) =
        WrittenFile(file.path, type, comments, FileProvider.getUriForFile(context, context.packageName + ".notes.files", file).toString())

    // Folders

    private suspend fun refreshFolders() {
        val stored: List<NotesFolder> = SwiftCore.call("notes.folder.list", Empty())
        folderState.update { old ->
            stored.map { folder -> old.find { it.id == folder.id }.let { folder.copy(status = it?.status, failed = it?.failed ?: false) } }
        }
    }

    override suspend fun saveFolder(folder: NotesFolder) {
        val saved = folder.copy(id = folder.id.ifEmpty { UUID.randomUUID().toString() })
        delivery.withLock { SwiftCore.call<NotesFolder, List<NotesFolder>>("notes.folder.save", saved) }
        refreshFolders()
        NotesWorker.schedule(context)
    }

    override suspend fun removeFolder(id: String) {
        delivery.withLock {
            SwiftCore.call<Id, List<NotesFolder>>("notes.folder.remove", Id(id))
            File(context.filesDir, "notes/mirror/$id").deleteRecursively()
            File(context.filesDir, "notes/mirror/$id.index").delete()
        }
        refreshFolders()
    }

    override suspend fun writeFolders() = delivery.withLock {
        refreshFolders()
        for (folder in folderState.value.filter { it.enabled }) {
            val (message, failed) = try {
                withContext(Dispatchers.IO) {
                    val mirror = NotesFolderMirror(folderAccess(folder.folder), File(context.filesDir, "notes/mirror/${folder.id}"))
                    val result = mirror.deliver { local ->
                        kotlinx.coroutines.runBlocking {
                            SwiftCore.call<Delivery, Delivered>("notes.folder.deliver", Delivery(folder.id, local.path))
                        }
                    }
                    result.message to result.failed
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                // A folder that was moved or whose permission was withdrawn says so on its row.
                val reason = if (error is SecurityException) "Choose the folder again." else error.message.orEmpty()
                "Couldn't write notes. $reason" to true
            }
            folderState.update { all -> all.map { if (it.id == folder.id) it.copy(status = message, failed = failed) else it } }
        }
    }

    // Readwise and Zotero. Nothing is sent by itself until the listener has sent once.

    private fun currentConnections() = Connections(
        readwise = secrets.get(READWISE) != null,
        zotero = if (secrets.get(ZOTERO) != null) prefs.getString(ZOTERO_NAME, "Connected") else null,
    )

    override suspend fun connectReadwise(token: String): SendResult {
        val trimmed = token.trim()
        require(trimmed.isNotEmpty()) { "Paste your Readwise access token." }
        secrets.set(READWISE, trimmed)
        connectionState.value = currentConnections()
        return SendResult("Readwise connected. Send Margins when you're ready.")
    }

    override suspend fun disconnectReadwise() = sending.withLock {
        secrets.set(READWISE, null)
        prefs.edit().remove(READWISE_AUTO).apply()
        SwiftCore.call<Empty, Empty>("notes.readwise.disconnect", Empty())
        connectionState.value = currentConnections()
    }

    override suspend fun sendReadwise(): SendResult = sending.withLock {
        val token = secrets.get(READWISE) ?: return SendResult("Connect Readwise first.", true)
        val sent: Sent = SwiftCore.call("notes.readwise.send", Token(token))
        if (!sent.failed) prefs.edit().putBoolean(READWISE_AUTO, true).apply()
        return SendResult(sent.message, sent.failed)
    }

    override suspend fun connectZotero(key: String): SendResult {
        val trimmed = key.trim()
        val account: Account = SwiftCore.call("notes.zotero.check", Token(trimmed))
        if (!account.canSendNotes) return SendResult("That key can't write notes. Make a key with library, notes and write access.", true)
        secrets.set(ZOTERO, trimmed)
        prefs.edit().putInt(ZOTERO_USER, account.userID).putString(ZOTERO_NAME, account.username ?: "Connected").apply()
        connectionState.value = currentConnections()
        return SendResult("Zotero connected. Send Margins when you're ready.")
    }

    override suspend fun disconnectZotero() = sending.withLock {
        secrets.set(ZOTERO, null)
        prefs.edit().remove(ZOTERO_USER).remove(ZOTERO_NAME).remove(ZOTERO_AUTO).apply()
        connectionState.value = currentConnections()
    }

    override suspend fun sendZotero(): SendResult = sending.withLock {
        val key = secrets.get(ZOTERO) ?: return SendResult("Connect Zotero first.", true)
        val sent: Sent = SwiftCore.call("notes.zotero.send", User(key, prefs.getInt(ZOTERO_USER, 0)))
        if (!sent.failed) prefs.edit().putBoolean(ZOTERO_AUTO, true).apply()
        return SendResult(sent.message, sent.failed)
    }

    override suspend fun zoteroStatus(): ZoteroStatus = SwiftCore.call("notes.zotero.status", UserOnly(prefs.getInt(ZOTERO_USER, 0)))

    override suspend fun addZoteroDOI(itemId: String, doi: String): Boolean =
        SwiftCore.call<Doi, Accepted>("notes.zotero.addDOI", Doi(prefs.getInt(ZOTERO_USER, 0), itemId, doi)).accepted

    /** One pass of everything that sends by itself. */
    suspend fun automaticPass() {
        writeFolders()
        if (prefs.getBoolean(READWISE_AUTO, false)) sendReadwise()
        if (prefs.getBoolean(ZOTERO_AUTO, false)) sendZotero()
    }

    // Comments in a copy of the file

    override suspend fun commentPlan(itemId: String, chosenUri: String?): CommentPlan {
        var chosen: Pair<String, String>? = null
        if (chosenUri != null) {
            val (file, name) = copyIn(chosenUri)
            val kind = name.substringAfterLast('.', "").lowercase()
            require(kind == "pdf" || kind == "docx") { "Choose a PDF or a Word (.docx) file." }
            chosen = file.path to kind
        }
        return SwiftCore.call("notes.comments.plan", PlanRequest(itemId, chosen?.first, chosen?.second))
    }

    override suspend fun writeComments(plan: CommentPlan, itemId: String, marginIds: List<String>, author: String): WrittenFile =
        withContext(Dispatchers.IO) {
            val source = File(requireNotNull(plan.originalPath) { "Choose the file you added." })
            val target = File(freshFolder("comments"), plan.fileName)
            if (plan.originalKind == "docx") {
                val result: Written = SwiftCore.call("notes.comments.word", Word(itemId, source.path, marginIds, author, target.path))
                written(target, DOCX, result.count)
            } else {
                PdfComments.open(context, source).use { pdf ->
                    // A file picked just now sits in the cache; one the app kept doesn't, and needs no check.
                    val picked = source.path.startsWith(context.cacheDir.path)
                    val spots: List<PdfSpot> = SwiftCore.call("notes.comments.locate", Locate(itemId, pdf.pages, picked))
                    val chosen = marginIds.toSet()
                    val words = plan.entries.filter { it.marginId in chosen }.associate { it.marginId to it.commentText }
                    val count = pdf.write(spots, words, author.trim().take(80), target)
                    written(target, "application/pdf", count)
                }
            }
        }

    // Transcripts

    override suspend fun importTranscript(uri: String): ImportedTranscriptResult {
        val (file, name) = copyIn(uri)
        return try {
            SwiftCore.call<Transcript, ImportedTranscriptResult>("notes.transcript.import", Transcript(file.path, name))
                .also { if (it.itemId != null) StoreChanges.changed() }
        } finally {
            file.parentFile?.deleteRecursively()
        }
    }

    // AI

    override suspend fun listeningFile(includeMarginWords: Boolean): ListeningFile = SwiftCore.call("notes.ai.review", Words(includeMarginWords))
    override suspend fun pasteRules(text: String): AIRules = SwiftCore.call("notes.ai.paste", Text(text))
    override suspend fun waitingRules(): AIRules = SwiftCore.call("notes.ai.waiting", Empty())
    override suspend fun turnOnRule(id: String): AIRules =
        SwiftCore.call<Id, AIRules>("notes.ai.turnOn", Id(id)).also { StoreChanges.changed() }
    override suspend fun dismissRule(id: String): AIRules = SwiftCore.call("notes.ai.dismiss", Id(id))
    override suspend fun brief(brief: AIBrief): String = SwiftCore.call<AIBrief, Prompt>("notes.ai.brief", brief).text
    override suspend fun tidyNote(): TidyNote = SwiftCore.call("notes.ai.tidyNote", Empty())
    override suspend fun readReply(text: String): AIReply = SwiftCore.call("notes.ai.reply", Text(text))

    // Files

    private fun freshFolder(kind: String): File {
        val root = File(context.cacheDir, "notes-$kind")
        // Only the newest is kept; an app still reading an older share has already opened it.
        root.deleteRecursively()
        return File(root, UUID.randomUUID().toString()).apply { mkdirs() }
    }

    private suspend fun copyIn(uri: String): Pair<File, String> = withContext(Dispatchers.IO) {
        val parsed = Uri.parse(uri)
        val name = (runCatching {
            context.contentResolver.query(parsed, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        }.getOrNull() ?: parsed.lastPathSegment ?: "file").substringAfterLast('/')
        val target = File(File(context.cacheDir, "notes-in/${UUID.randomUUID()}").apply { mkdirs() }, name)
        val input = requireNotNull(context.contentResolver.openInputStream(parsed)) { "That file can't be opened." }
        input.use { source -> target.outputStream().use { source.copyTo(it) } }
        target to name
    }

    /** Writes notes every minute while one of the app's screens is in front. */
    fun startWritingWhileInFront(application: Application, scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)) {
        var loop: Job? = null
        application.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            override fun onActivityResumed(activity: Activity) {
                loop?.cancel()
                loop = scope.launch {
                    while (true) {
                        delay(5_000)
                        val seen = StoreChanges.version.value
                        try {
                            automaticPass()
                        } catch (error: CancellationException) {
                            throw error
                        } catch (_: Exception) {
                            // The Library isn't open yet, or a send failed. The next minute tries again.
                        }
                        // Sooner when the Library changes, so a new Margin reaches its folder without the wait.
                        withTimeoutOrNull(55_000) { StoreChanges.version.first { it != seen } }
                    }
                }
            }
            override fun onActivityPaused(activity: Activity) { loop?.cancel() }
            override fun onActivityCreated(activity: Activity, state: Bundle?) {}
            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityStopped(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
    }

    companion object {
        // The app and the background worker each make their own service, so these are the process's, not the instance's.
        /** Held over a folder's copy, write and copy back, and over changes to the folder list. */
        private val delivery = Mutex()
        /** Held over a send and its record of what was sent, so nothing goes twice. */
        private val sending = Mutex()

        private const val READWISE = "readwise"
        private const val READWISE_AUTO = "readwiseAuto"
        private const val ZOTERO = "zotero"
        private const val ZOTERO_USER = "zoteroUser"
        private const val ZOTERO_NAME = "zoteroName"
        private const val ZOTERO_AUTO = "zoteroAuto"
        const val DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    }
}
