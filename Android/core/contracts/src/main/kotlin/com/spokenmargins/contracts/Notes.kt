package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.serialization.Serializable

/** Taking Margins out to the listener's own tools, and bringing AI replies and meeting transcripts in. */

@Serializable
data class ExportSessionChoice(val id: String, val label: String, val percent: Int = 0, val marginCount: Int = 0)

@Serializable
data class ExportChoices(val title: String, val sourceTextAvailable: Boolean, val sessions: List<ExportSessionChoice>)

@Serializable
data class ExportOptions(
    val sessionId: String = "",
    val format: String = "markdown",
    val includeMargins: Boolean = true,
    val includeReflections: Boolean = true,
    val includeReference: Boolean = true,
    val includeListeningMap: Boolean = true,
    val includeSourceText: Boolean = false,
)

@Serializable
data class ExportedText(val fileName: String, val text: String)

/** One folder that Margin notes are written into. [folder] is the Android tree URI. */
@Serializable
data class NotesFolder(
    val id: String,
    val name: String,
    val folder: String,
    val starredOnly: Boolean = false,
    val includesContext: Boolean = true,
    val originalTranscript: Boolean = false,
    val onePerSource: Boolean = false,
    val linksNotes: Boolean = false,
    val enabled: Boolean = true,
    /** The last write's result, when there has been one. */
    val status: String? = null,
    val failed: Boolean = false,
)

data class SendResult(val message: String, val failed: Boolean = false)

data class Connections(
    val readwise: Boolean = false,
    /** The Zotero account's name; null when not connected. */
    val zotero: String? = null,
)

@Serializable
data class SkippedPaper(val itemId: String, val title: String, val reason: String, val canAddDOI: Boolean = false)

@Serializable
data class ZoteroStatus(val notes: Int = 0, val skipped: List<SkippedPaper> = emptyList())

@Serializable
data class CommentEntry(
    val marginId: String,
    val sentenceText: String = "",
    val precedingText: String = "",
    val commentText: String = "",
    val pageIndex: Int? = null,
    /** "included", "transcriptPending" or "noTranscript". */
    val status: String = "included",
)

@Serializable
data class CommentPlan(
    val title: String,
    /** "pdf" or "docx"; null when this phone has no copy of the file and the listener must choose it. */
    val originalKind: String? = null,
    val originalPath: String? = null,
    val pageCount: Int = 0,
    val fileName: String = "",
    val entries: List<CommentEntry> = emptyList(),
)

/** A file written for the listener to share or save. */
data class WrittenFile(
    val path: String,
    val mimeType: String,
    val comments: Int = 0,
    /** The content URI another app reads it through. */
    val uri: String = "",
)

@Serializable
data class ImportedTranscriptResult(val outcome: String, val itemId: String? = null, val title: String? = null, val message: String? = null)

@Serializable
data class ListeningFile(val fileName: String, val text: String, val played: Int = 0, val shows: Int = 0, val margins: Int = 0)

@Serializable
data class AIRuleCard(val id: String, val sentence: String, val why: String? = null)

@Serializable
data class AILeftOutRule(val id: String, val text: String, val reason: String)

@Serializable
data class AIRules(
    val rules: List<AIRuleCard> = emptyList(),
    val leftOut: List<AILeftOutRule> = emptyList(),
    val worthSending: List<String> = emptyList(),
) {
    val isEmpty get() = rules.isEmpty() && leftOut.isEmpty() && worthSending.isEmpty()
}

@Serializable
data class TidyNote(val text: String, val canCopy: Boolean)

@Serializable
data class AIBrief(
    /** "newShows", "crashCourse", "friend" or "tidy". */
    val tile: String,
    val topic: String = "",
    val name: String = "",
    val size: String = "",
    val level: String = "",
    val pace: String = "",
    val friendTime: String = "",
)

@Serializable
data class AIReplyLink(val url: String, val title: String? = null, val follow: Boolean = false)

@Serializable
data class AIReply(val title: String? = null, val links: List<AIReplyLink> = emptyList(), val skipped: Int = 0, val message: String? = null)

/** Every method that can fail throws with a message the listener can read. URIs are Android content URIs. */
interface NotesRepository {
    val folders: Flow<List<NotesFolder>>
    val connections: Flow<Connections>

    suspend fun exportChoices(itemId: String): ExportChoices
    suspend fun export(options: ExportOptions): ExportedText
    suspend fun exportAll(): ExportedText

    /** One Margin as files to share: its recording when it has one, then its Markdown note when it has words. */
    suspend fun exportMargin(marginId: String): List<WrittenFile>

    /** Puts [text] in a file another app can read, and returns its path. */
    suspend fun shareableFile(file: ExportedText): WrittenFile

    suspend fun saveFolder(folder: NotesFolder)
    suspend fun removeFolder(id: String)
    /** Writes new and changed notes into every switched-on folder. Notes the listener edited are left alone. */
    suspend fun writeFolders()

    suspend fun connectReadwise(token: String): SendResult
    suspend fun disconnectReadwise()
    suspend fun sendReadwise(): SendResult
    suspend fun connectZotero(key: String): SendResult
    suspend fun disconnectZotero()
    suspend fun sendZotero(): SendResult
    suspend fun zoteroStatus(): ZoteroStatus
    suspend fun addZoteroDOI(itemId: String, doi: String): Boolean

    /** [chosenUri] is the original file, when the listener had to pick it. */
    suspend fun commentPlan(itemId: String, chosenUri: String? = null): CommentPlan
    suspend fun writeComments(plan: CommentPlan, itemId: String, marginIds: List<String>, author: String): WrittenFile

    suspend fun importTranscript(uri: String): ImportedTranscriptResult

    suspend fun listeningFile(includeMarginWords: Boolean): ListeningFile
    suspend fun pasteRules(text: String): AIRules
    suspend fun waitingRules(): AIRules
    suspend fun turnOnRule(id: String): AIRules
    suspend fun dismissRule(id: String): AIRules
    suspend fun brief(brief: AIBrief): String
    /** What the Tidy my shows brief carries, and which followed shows stay on the phone. */
    suspend fun tidyNote(): TidyNote
    suspend fun readReply(text: String): AIReply

    /** What a screen gets before the real service is wired in. */
    object Unavailable : NotesRepository {
        override val folders: Flow<List<NotesFolder>> = MutableStateFlow(emptyList())
        override val connections: Flow<Connections> = MutableStateFlow(Connections())
        private fun none(): Nothing = throw UnsupportedOperationException("Notes and exports aren't available here.")
        override suspend fun exportChoices(itemId: String) = none()
        override suspend fun export(options: ExportOptions) = none()
        override suspend fun exportAll() = none()
        override suspend fun exportMargin(marginId: String) = none()
        override suspend fun shareableFile(file: ExportedText) = none()
        override suspend fun saveFolder(folder: NotesFolder) = none()
        override suspend fun removeFolder(id: String) = none()
        override suspend fun writeFolders() = none()
        override suspend fun connectReadwise(token: String) = none()
        override suspend fun disconnectReadwise() = none()
        override suspend fun sendReadwise() = none()
        override suspend fun connectZotero(key: String) = none()
        override suspend fun disconnectZotero() = none()
        override suspend fun sendZotero() = none()
        override suspend fun zoteroStatus() = none()
        override suspend fun addZoteroDOI(itemId: String, doi: String) = none()
        override suspend fun commentPlan(itemId: String, chosenUri: String?) = none()
        override suspend fun writeComments(plan: CommentPlan, itemId: String, marginIds: List<String>, author: String) = none()
        override suspend fun importTranscript(uri: String) = none()
        override suspend fun listeningFile(includeMarginWords: Boolean) = none()
        override suspend fun pasteRules(text: String) = none()
        override suspend fun waitingRules() = AIRules()
        override suspend fun turnOnRule(id: String) = none()
        override suspend fun dismissRule(id: String) = none()
        override suspend fun brief(brief: AIBrief) = none()
        override suspend fun tidyNote() = none()
        override suspend fun readReply(text: String) = none()
    }
}
