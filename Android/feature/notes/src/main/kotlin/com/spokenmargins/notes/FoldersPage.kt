package com.spokenmargins.notes

import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.NotesFolder
import com.spokenmargins.contracts.NotesRepository
import com.spokenmargins.design.MarginTheme

/** The folder's own name, from its tree URI. */
internal fun folderName(tree: Uri): String =
    runCatching { DocumentsContract.getTreeDocumentId(tree).substringAfterLast(':').substringAfterLast('/') }.getOrNull()
        ?.takeIf { it.isNotBlank() } ?: "Notes folder"

@Composable
internal fun FoldersPage(notes: NotesRepository, messages: Messages) {
    val folders by notes.folders.collectAsState(emptyList())
    val context = LocalContext.current
    var replacing by remember { mutableStateOf<NotesFolder?>(null) }
    var removing by remember { mutableStateOf<NotesFolder?>(null) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        val old = replacing
        replacing = null
        if (uri == null) return@rememberLauncherForActivityResult
        messages.run {
            context.contentResolver.takePersistableUriPermission(
                uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            notes.saveFolder(old?.copy(folder = uri.toString()) ?: NotesFolder("", folderName(uri), uri.toString()))
            notes.writeFolders()
        }
    }
    Note("Each new Margin becomes a Markdown note in the folder, such as an Obsidian vault. A note you edit is left as you wrote it. Recordings and full source text aren't written. If the folder syncs to a cloud, so do the notes.")
    for (folder in folders) {
        fun change(next: NotesFolder) = messages.run { notes.saveFolder(next); notes.writeFolders() }
        Panel {
            SectionTitle(folder.name)
            folder.status?.let { status ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (folder.failed) Icon(Icons.Filled.Warning, "Needs attention", tint = MarginTheme.colors.ochreText, modifier = Modifier.padding(end = 8.dp))
                    Text(status, style = MaterialTheme.typography.bodySmall)
                }
            }
            SwitchRow("Write notes here", folder.enabled) { change(folder.copy(enabled = it)) }
            SectionTitle("Each note")
            Choices(listOf(false to "One per Margin", true to "One per source"), folder.onePerSource) { change(folder.copy(onePerSource = it)) }
            Note(if (folder.onePerSource) "Written when you finish a source." else "Written as you make it.")
            if (!folder.onePerSource) {
                SwitchRow("Only starred Margins", folder.starredOnly) { change(folder.copy(starredOnly = it)) }
                SwitchRow("Include the passage around it", folder.includesContext) { change(folder.copy(includesContext = it)) }
                SwitchRow("Original transcript, not the cleaned one", folder.originalTranscript) { change(folder.copy(originalTranscript = it)) }
            }
            SwitchRow("Link notes for Obsidian", folder.linksNotes) { change(folder.copy(linksNotes = it)) }
            TextButton({ replacing = folder; pick.launch(null) }) { Text("Choose the folder again") }
            TextButton({ removing = folder }) { Text("Remove", color = MarginTheme.colors.dangerText) }
        }
    }
    PrimaryButton(if (folders.isEmpty()) "Choose a notes folder" else "Add a folder") { replacing = null; pick.launch(null) }
    if (folders.isNotEmpty()) SecondaryButton("Write now") { messages.run { notes.writeFolders() } }
    removing?.let { folder ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text("Remove ${folder.name}?") },
            text = { Text("No more notes are written there. Notes already written stay.") },
            confirmButton = { TextButton({ removing = null; messages.run { notes.removeFolder(folder.id) } }) { Text("Remove") } },
            dismissButton = { TextButton({ removing = null }) { Text("Keep") } },
        )
    }
}
