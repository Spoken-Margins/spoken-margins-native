package com.spokenmargins.notes

import com.spokenmargins.contracts.*
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.MutableStateFlow

/** Notes and exports with enough in them that every part of a screen shows. */
internal class FakeNotes : NotesRepository {
    val calls = mutableListOf<String>()
    override val folders = MutableStateFlow(listOf(
        NotesFolder("f1", "Obsidian", "content://vault", linksNotes = true, status = "4 notes written."),
        NotesFolder("f2", "Old drive", "content://old", onePerSource = true, failed = true, status = "That folder can't be opened. Choose it again."),
    ))
    override val connections = MutableStateFlow(Connections(readwise = true, zotero = "mara"))

    override suspend fun exportChoices(itemId: String) = ExportChoices("Tides and timekeeping", true, listOf(
        ExportSessionChoice("s1", "22 December, 68% heard, 2 Margins", 68, 2), ExportSessionChoice("s2", "18 December, 20% heard", 20, 0)))
    /** Leaves the first export unfinished, as a long one is when a choice changes. */
    var holdFirstExport = false
    override suspend fun export(options: ExportOptions): ExportedText {
        if (holdFirstExport) { holdFirstExport = false; awaitCancellation() }
        return ExportedText("Tides.md", "# Tides and timekeeping\n\n> The sea was the first clock.\n\nLovely opening line.")
    }
    override suspend fun exportAll() = ExportedText("All Margins.md", "# All Margins")
    override suspend fun exportMargin(marginId: String) = emptyList<WrittenFile>()
    override suspend fun shareableFile(file: ExportedText) = WrittenFile("/fake", "text/markdown", uri = "content://fake")

    override suspend fun saveFolder(folder: NotesFolder) { calls += "save:${folder.id}" }
    override suspend fun removeFolder(id: String) { calls += "remove:$id" }
    override suspend fun writeFolders() { calls += "write" }

    override suspend fun connectReadwise(token: String) = SendResult("Connected to Readwise.")
    override suspend fun disconnectReadwise() {}
    override suspend fun sendReadwise() = SendResult("Sent 3 Margins to Readwise.")
    override suspend fun connectZotero(key: String) = SendResult("Connected.")
    override suspend fun disconnectZotero() {}
    override suspend fun sendZotero() = SendResult("Sent 2 notes to Zotero.")
    override suspend fun zoteroStatus() = ZoteroStatus(2, listOf(SkippedPaper("item-paper", "Attention in noisy rooms", "No DOI or arXiv id to find it by.", canAddDOI = true)))
    override suspend fun addZoteroDOI(itemId: String, doi: String) = true

    override suspend fun commentPlan(itemId: String, chosenUri: String?) = CommentPlan(
        "Tides and timekeeping", "pdf", "/fake/paper.pdf", 3, "Tides with Margins.pdf", listOf(
            CommentEntry("m1", "The sea was the first clock.", commentText = "Lovely opening line.", pageIndex = 0),
            CommentEntry("m2", "Harbours kept their hours by it.", status = "transcriptPending", pageIndex = 1),
        ))
    override suspend fun writeComments(plan: CommentPlan, itemId: String, marginIds: List<String>, author: String) =
        WrittenFile("/fake", "application/pdf", marginIds.size, "content://fake")

    override suspend fun importTranscript(uri: String) = ImportedTranscriptResult("added", "item-article", "Planning meeting")

    private val rules = AIRules(
        listOf(AIRuleCard("r1", "Skip the adverts in Long Now Radio.", "You skipped them every time.")),
        listOf(AILeftOutRule("r2", "Email me a digest.", "The app can't send email.")),
        listOf("The part on salt wages, for Sam."),
    )
    override suspend fun listeningFile(includeMarginWords: Boolean) = ListeningFile("listening.md", "text")
    override suspend fun pasteRules(text: String) = rules
    override suspend fun waitingRules() = rules
    override suspend fun turnOnRule(id: String): AIRules { calls += "on:$id"; return rules.copy(rules = emptyList()) }
    override suspend fun dismissRule(id: String) = rules
    override suspend fun brief(brief: AIBrief) = "brief"
    var tidy = TidyNote("The brief lists the names and links of the 12 shows you follow.", canCopy = true)
    override suspend fun tidyNote() = tidy
    override suspend fun readReply(text: String) = AIReply()
}
