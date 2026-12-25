package com.spokenmargins.notes

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.ExportedText
import com.spokenmargins.contracts.NotesRepository
import com.spokenmargins.contracts.WrittenFile
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** Runs a page's actions one at a time and shows what came of them in the snackbar. */
internal class Messages(private val scope: CoroutineScope, val host: SnackbarHostState) {
    var busy by mutableStateOf(false)
        private set

    fun run(action: suspend () -> Unit) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                action()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                say(error.message ?: "That didn't work. Try again.")
            } finally {
                busy = false
            }
        }
    }

    fun say(message: String) {
        scope.launch {
            host.currentSnackbarData?.dismiss()
            host.showSnackbar(message, withDismissAction = true, duration = SnackbarDuration.Long)
        }
    }
}

@Composable
internal fun PageScaffold(title: String, back: () -> Unit, content: @Composable ColumnScope.(Messages) -> Unit) {
    val scope = rememberCoroutineScope()
    val messages = remember(title) { Messages(scope, SnackbarHostState()) }
    Scaffold(
        topBar = {
            // Not a TopAppBar: its height is fixed, and a long title at large text is cut off.
            Surface(color = MaterialTheme.colorScheme.surface) {
                Row(
                    Modifier.fillMaxWidth().statusBarsPadding().heightIn(min = 64.dp).padding(horizontal = 4.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    IconButton(onClick = back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                    Text(title, Modifier.weight(1f).padding(start = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge)
                }
            }
        },
        snackbarHost = { SnackbarHost(messages.host, Modifier.semantics { liveRegion = LiveRegionMode.Polite }) },
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            // The room is kept, so nothing moves when work starts.
            Box(Modifier.fillMaxWidth().height(4.dp)) { if (messages.busy) LinearProgressIndicator(Modifier.fillMaxWidth()) }
            Column(
                Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) { content(messages) }
        }
    }
}

@Composable
internal fun Panel(content: @Composable ColumnScope.() -> Unit) {
    Surface(
        color = MarginTheme.colors.panel, contentColor = MaterialTheme.colorScheme.onSurface, shape = MaterialTheme.shapes.medium,
        border = BorderStroke(0.75.dp, MarginTheme.colors.border), modifier = Modifier.fillMaxWidth(),
    ) { Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp), content = content) }
}

@Composable
internal fun DoorRow(icon: ImageVector, title: String, detail: String, onClick: () -> Unit) {
    Surface(
        color = MarginTheme.colors.panel, contentColor = MaterialTheme.colorScheme.onSurface, shape = MaterialTheme.shapes.medium,
        border = BorderStroke(0.75.dp, MarginTheme.colors.border),
        modifier = Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick),
    ) {
        Row(Modifier.padding(16.dp).heightIn(min = 40.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, tint = MarginTheme.colors.evergreen)
            Column(Modifier.weight(1f).padding(horizontal = 16.dp)) {
                Text(title, style = MaterialTheme.typography.titleMedium)
                Text(detail, style = MaterialTheme.typography.bodySmall, color = MarginTheme.colors.secondaryText)
            }
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = MarginTheme.colors.secondaryText)
        }
    }
}

@Composable
internal fun SectionTitle(text: String) {
    Text(text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 4.dp).semantics { heading() })
}

@Composable
internal fun Note(text: String) = Text(text, style = MaterialTheme.typography.bodySmall, color = MarginTheme.colors.secondaryText)

@Composable
internal fun SwitchRow(title: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(checked, role = Role.Switch, onValueChange = onChange),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, Modifier.weight(1f).padding(end = 12.dp))
        Switch(checked, onCheckedChange = null)
    }
}

/** One choice from a few, wrapping at large text. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun <T> Choices(options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for ((value, label) in options) {
            FilterChip(value == selected, onClick = { onSelect(value) }, label = { Text(label) })
        }
    }
}

@Composable
internal fun PrimaryButton(text: String, enabled: Boolean = true, onClick: () -> Unit) {
    Button(onClick, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = enabled) { Text(text) }
}

@Composable
internal fun SecondaryButton(text: String, enabled: Boolean = true, onClick: () -> Unit) {
    // Named, because the default looks switched off on this palette.
    OutlinedButton(
        onClick, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = enabled,
        colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.primary),
    ) { Text(text) }
}

internal fun shareFile(context: Context, file: WrittenFile) {
    val uri = Uri.parse(file.uri)
    val send = Intent(Intent.ACTION_SEND).setType(file.mimeType).putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    send.clipData = ClipData.newRawUri(null, uri)
    context.startActivity(Intent.createChooser(send, null))
}

/** Opens Android's share sheet with [ExportedText] as a file. */
@Composable
internal fun rememberShare(notes: NotesRepository, messages: Messages): suspend (ExportedText) -> Unit {
    val context = LocalContext.current
    return remember(notes, context) { { text -> shareFile(context, notes.shareableFile(text)) } }
}

internal fun copyText(context: Context, text: String) {
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Spoken Margins", text))
}

internal fun pasteText(context: Context): String =
    context.getSystemService(ClipboardManager::class.java).primaryClip?.takeIf { it.itemCount > 0 }
        ?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty()
