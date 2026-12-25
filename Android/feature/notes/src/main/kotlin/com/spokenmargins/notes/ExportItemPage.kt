package com.spokenmargins.notes

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.*
import kotlinx.coroutines.CancellationException

/** A searchable list of the Library, to choose one item. */
@Composable
internal fun ItemPicker(services: Services, onPick: (LibraryItem) -> Unit) {
    val items by services.library.items.collectAsState(emptyList())
    var query by rememberSaveable { mutableStateOf("") }
    if (items.isEmpty()) {
        Panel { Text("Nothing in your Library yet. Add something and listen, then come back.") }
        return
    }
    if (items.size > 6) OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth(), label = { Text("Find an item") }, singleLine = true)
    val shown = items.filter { it.title.contains(query.trim(), ignoreCase = true) }
    Panel {
        for (item in shown.take(30)) {
            Column(Modifier.fillMaxWidth().clickable { onPick(item) }.heightIn(min = 48.dp).padding(vertical = 8.dp)) {
                Text(item.title, style = MaterialTheme.typography.titleMedium)
                Note(listOfNotNull(item.sourceTitle ?: item.author, "${item.marginCount} ${if (item.marginCount == 1) "Margin" else "Margins"}").joinToString(" · "))
            }
        }
        if (shown.size > 30) Note("${shown.size - 30} more. Type to narrow the list.")
        if (shown.isEmpty()) Text("No item has that in its title.")
    }
}

@Composable
internal fun ColumnScope.ExportItemPage(services: Services, messages: Messages) {
    var itemId by rememberSaveable { mutableStateOf<String?>(null) }
    val id = itemId
    if (id == null) {
        ItemPicker(services) { itemId = it.id }
        return
    }
    ExportOptionsPage(services.notes, id, messages) { itemId = null }
}

@Composable
internal fun ColumnScope.ExportOptionsPage(notes: NotesRepository, itemId: String, messages: Messages, change: () -> Unit) {
    var choices by remember(itemId) { mutableStateOf<ExportChoices?>(null) }
    var options by remember(itemId) { mutableStateOf(ExportOptions()) }
    var preview by remember(itemId) { mutableStateOf<ExportedText?>(null) }
    var showPreview by rememberSaveable { mutableStateOf(false) }
    val context = LocalContext.current
    val share = rememberShare(notes, messages)

    LaunchedEffect(itemId) {
        try {
            notes.exportChoices(itemId).also { loaded ->
                choices = loaded
                options = options.copy(sessionId = loaded.sessions.firstOrNull()?.id.orEmpty())
            }
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            messages.say(error.message ?: "That item couldn't be read.")
        }
    }
    // A preview of the old choices is never shared: it goes as soon as a choice changes.
    LaunchedEffect(options) {
        preview = null
        if (options.sessionId.isNotEmpty()) {
            try {
                preview = notes.export(options)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                messages.say(error.message ?: "That export couldn't be built.")
            }
        }
    }
    val loaded = choices ?: return
    Text(loaded.title, style = MaterialTheme.typography.titleLarge)
    TextButton(change) { Text("Choose another item") }
    if (loaded.sessions.isEmpty()) {
        Panel {
            Text("Nothing to export yet", style = MaterialTheme.typography.titleMedium)
            Text("Listen to this, and each listening session can be exported here.")
        }
        return
    }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/*")) { uri ->
        val file = preview
        if (uri != null && file != null) messages.run {
            context.contentResolver.openOutputStream(uri, "wt")!!.use { it.write(file.text.encodeToByteArray()) }
            messages.say("Saved.")
        }
    }
    Panel {
        if (loaded.sessions.size > 1) {
            SectionTitle("Session")
            Choices(loaded.sessions.map { it.id to it.label }, options.sessionId) { options = options.copy(sessionId = it) }
        } else {
            Note(loaded.sessions.single().label)
        }
        SectionTitle("Format")
        Choices(listOf("markdown" to "Markdown", "json" to "JSON"), options.format) { options = options.copy(format = it) }
        Note(if (options.format == "json") "For scripts. Spoken Margins can't import it back." else "For notes apps and AI chats.")
    }
    Panel {
        SectionTitle("Include")
        SwitchRow("Margins", options.includeMargins) { options = options.copy(includeMargins = it) }
        SwitchRow("Summaries and AI replies", options.includeReflections) { options = options.copy(includeReflections = it) }
        SwitchRow("Source link", options.includeReference) { options = options.copy(includeReference = it) }
        SwitchRow("Listening map", options.includeListeningMap) { options = options.copy(includeListeningMap = it) }
        if (loaded.sourceTextAvailable) SwitchRow("Source text", options.includeSourceText) { options = options.copy(includeSourceText = it) }
    }
    val ready = preview
    PrimaryButton("Share", ready != null) { messages.run { share(ready!!) } }
    SecondaryButton("Copy", ready != null) { copyText(context, ready!!.text); messages.say("Copied.") }
    SecondaryButton("Save to a file", ready != null) { save.launch(ready!!.fileName) }
    TextButton({ showPreview = !showPreview }, enabled = ready != null) { Text(if (showPreview) "Hide preview" else "Preview") }
    if (showPreview && ready != null) {
        Panel {
            val long = ready.text.length > 8_000
            if (long) Note("Preview cut short. Share, Copy and Save use the whole export.")
            SelectionContainer { Text(ready.text.take(8_000), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall) }
        }
    }
}
