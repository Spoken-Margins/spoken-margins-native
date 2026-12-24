package com.spokenmargins.notes

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.*
import kotlinx.coroutines.CancellationException

private const val DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

@Composable
internal fun ColumnScope.CommentsPage(services: Services, messages: Messages) {
    var itemId by rememberSaveable { mutableStateOf<String?>(null) }
    val id = itemId
    if (id == null) {
        Note("Choose a PDF or Word document you added. Only your own Margins go in; spoken ones go as their words.")
        ItemPicker(services) { itemId = it.id }
        return
    }
    CommentPlanPage(services.notes, id, messages) { itemId = null }
}

@Composable
internal fun CommentPlanPage(notes: NotesRepository, itemId: String, messages: Messages, change: () -> Unit) {
    var plan by remember(itemId) { mutableStateOf<CommentPlan?>(null) }
    var leftOut by remember(itemId) { mutableStateOf(emptySet<String>()) }
    var author by rememberSaveable { mutableStateOf("") }
    val context = LocalContext.current
    LaunchedEffect(itemId) {
        try {
            plan = notes.commentPlan(itemId)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            messages.say(error.message ?: "That item couldn't be read.")
        }
    }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) messages.run { plan = notes.commentPlan(itemId, uri.toString()) }
    }
    val loaded = plan ?: return
    Text(loaded.title, style = MaterialTheme.typography.titleLarge)
    TextButton(change) { Text("Choose another item") }
    if (loaded.entries.isEmpty()) {
        Panel { Text("You have no Margins on this text yet.") }
        return
    }
    if (loaded.originalPath == null) {
        Panel {
            Text("Choose the file you added")
            Note("This phone has no copy of it. The file you choose isn't changed.")
        }
    }
    Panel {
        for (entry in loaded.entries) {
            val included = entry.status == "included"
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(
                included && entry.marginId !in leftOut, enabled = included, role = Role.Checkbox,
            ) { leftOut = if (it) leftOut - entry.marginId else leftOut + entry.marginId }) {
                Checkbox(included && entry.marginId !in leftOut, onCheckedChange = null, enabled = included)
                Column(Modifier.padding(start = 12.dp)) {
                    Text(
                        if (included) entry.commentText
                        else if (entry.status == "transcriptPending") "Words still being written out" else "No words to send",
                    )
                    entry.pageIndex?.let { Note("Page ${it + 1}") }
                    if (entry.sentenceText.isNotBlank()) Note("On: " + entry.sentenceText.trim().take(120))
                }
            }
        }
    }
    OutlinedTextField(author, { author = it.take(80) }, Modifier.fillMaxWidth(), label = { Text("Your name on the comments") }, singleLine = true)
    val ids = loaded.entries.filter { it.status == "included" && it.marginId !in leftOut }.map { it.marginId }
    if (loaded.originalPath == null) {
        PrimaryButton("Choose the file") { pick.launch(arrayOf("application/pdf", DOCX)) }
    } else {
        PrimaryButton(if (ids.size == 1) "Share a copy with 1 comment" else "Share a copy with ${ids.size} comments", ids.isNotEmpty()) {
            messages.run { shareFile(context, notes.writeComments(loaded, itemId, ids, author)) }
        }
        SecondaryButton("Use a different file") { pick.launch(arrayOf("application/pdf", DOCX)) }
    }
}
