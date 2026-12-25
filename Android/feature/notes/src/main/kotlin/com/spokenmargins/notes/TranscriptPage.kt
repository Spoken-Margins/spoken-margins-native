package com.spokenmargins.notes

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import com.spokenmargins.contracts.ImportedTranscriptResult
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.NotesRepository

@Composable
internal fun TranscriptPage(notes: NotesRepository, navigator: Navigator, messages: Messages) {
    var result by remember { mutableStateOf<ImportedTranscriptResult?>(null) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) messages.run { result = notes.importTranscript(uri.toString()) }
    }
    Panel {
        Text("Listen to a meeting and leave Margins on it.")
        Note("Works with .vtt and .srt captions, and .txt or .docx transcripts that name their speakers.")
    }
    PrimaryButton("Choose a transcript") { pick.launch(arrayOf("*/*")) }
    result?.let { outcome ->
        Panel {
            val id = outcome.itemId
            if (id != null) {
                Text(if (outcome.outcome == "readded") "Already in your Library" else "Added to your Library")
                Note(outcome.title.orEmpty())
                SecondaryButton("Open it") { navigator.openItem(id) }
            } else {
                Text(outcome.message ?: "That file couldn't be added.")
            }
        }
    }
}
