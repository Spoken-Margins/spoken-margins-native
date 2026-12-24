package com.spokenmargins.margins

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import com.spokenmargins.contracts.ExportOptions
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.WrittenFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/*
 * Export means yourself or your tools (#1866, #3211); sharing with a friend is another button. The notes service writes
 * the files, and this asks the one question and opens the share sheet.
 */

internal fun shareIntent(files: List<WrittenFile>): Intent {
    val uris = files.map { Uri.parse(it.uri) }
    val send = if (uris.size == 1) {
        Intent(Intent.ACTION_SEND).setType(files.single().mimeType).putExtra(Intent.EXTRA_STREAM, uris.single())
    } else {
        val type = files.map { it.mimeType }.distinct().singleOrNull() ?: "*/*"
        Intent(Intent.ACTION_SEND_MULTIPLE).setType(type).putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
    }
    // The clip carries the read permission to every file, not only the first.
    send.clipData = ClipData.newRawUri(null, uris.first()).apply { uris.drop(1).forEach { addItem(ClipData.Item(it)) } }
    send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    return send
}

private sealed interface ExportQuestion {
    data class TextOrAudio(val files: List<WrittenFile>) : ExportQuestion
    data class WhichSession(val itemId: String, val sessions: List<Pair<String, String>>) : ExportQuestion
}

internal class Exporter(val margin: (String) -> Unit, val item: (String) -> Unit, val error: String?)

/** The export actions for a screen, with the dialog they raise. */
@Composable
internal fun rememberExporter(services: Services): Exporter {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var question by remember { mutableStateOf<ExportQuestion?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }

    fun run(work: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                work()
            } catch (failure: CancellationException) {
                throw failure
            } catch (failure: Exception) {
                error = failure.message ?: "That couldn't be exported."
            } finally {
                busy = false
            }
        }
    }
    suspend fun session(itemId: String, sessionId: String) {
        val file = services.notes.shareableFile(services.notes.export(ExportOptions(sessionId = sessionId)))
        share(context, listOf(file))
    }

    when (val asked = question) {
        is ExportQuestion.TextOrAudio -> AlertDialog(
            onDismissRequest = { question = null },
            title = { Text("Export this Margin") },
            text = { Text("Take the recording too?") },
            confirmButton = { TextButton(onClick = { question = null; share(context, asked.files) }) { Text("Audio and text") } },
            dismissButton = {
                TextButton(onClick = { question = null; share(context, asked.files.filterNot { it.mimeType.startsWith("audio/") }) }) {
                    Text("Text only")
                }
            },
        )
        is ExportQuestion.WhichSession -> AlertDialog(
            onDismissRequest = { question = null },
            title = { Text("Which listening?") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    for ((id, label) in asked.sessions) {
                        TextButton(onClick = { question = null; run { session(asked.itemId, id) } }, Modifier.fillMaxWidth().touchTarget) {
                            Text(label)
                        }
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = { question = null }) { Text("Cancel") } },
        )
        null -> Unit
    }

    return Exporter(
        margin = { id ->
            run {
                val files = services.notes.exportMargin(id)
                val (audio, text) = files.partition { it.mimeType.startsWith("audio/") }
                if (audio.isNotEmpty() && text.isNotEmpty()) question = ExportQuestion.TextOrAudio(files) else share(context, files)
            }
        },
        item = { itemId ->
            run {
                val sessions = services.notes.exportChoices(itemId).sessions
                if (sessions.size > 1) question = ExportQuestion.WhichSession(itemId, sessions.map { it.id to it.label })
                else session(itemId, sessions.singleOrNull()?.id.orEmpty())
            }
        },
        error = error,
    )
}

private fun share(context: Context, files: List<WrittenFile>) {
    if (files.isNotEmpty()) context.startActivity(Intent.createChooser(shareIntent(files), null))
}
