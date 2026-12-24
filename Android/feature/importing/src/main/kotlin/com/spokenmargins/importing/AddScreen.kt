package com.spokenmargins.importing

import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import kotlinx.coroutines.launch

/** The file types the picker offers. Providers often call Markdown and `.spokenmargins` something generic, so all show. */
private val PICKABLE = arrayOf("*/*")

@Composable
fun AddScreen(services: Services, navigator: Navigator) {
    val model = viewModel { ImportModel(services.importer) }
    val state by model.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
        scope.launch {
            val copies = uris.map { IncomingFiles.copy(context, it) }
            model.add(copies.filterNotNull().map { Incoming(it) })
            if (copies.any { it == null }) model.report("A file couldn't be read. Try choosing it again.")
        }
    }

    LaunchedEffect(state.packet) {
        state.packet?.let {
            model.packetOpened()
            navigator.openPacket(it)
        }
    }

    AddContent(
        state = state,
        onBack = navigator::back,
        onPaste = { model.paste(clipboardText(context)) },
        onLink = { model.paste(it) },
        onText = { title, text -> model.add(ImportRequest.PlainText(title.ifBlank { null }, text)) },
        onFiles = { picker.launch(PICKABLE) },
    ) {
        ImportOutcomes(
            state,
            onOpen = { navigator.openItem(it.itemId) },
            onFollow = { show ->
                scope.launch {
                    runCatching { services.following.follow(show.feedURL) }
                        .onSuccess { model.followed() }
                        .onFailure { model.report("Couldn't follow ${show.title}. Try again.") }
                }
            },
            onChoose = model::choose,
            onCancelReview = model::cancelReview,
        )
    }
}

/** What Paste takes: the clipboard's text, or its web address. */
private fun clipboardText(context: Context): String {
    val clip = context.getSystemService(ClipboardManager::class.java)?.primaryClip ?: return ""
    val item = clip.takeIf { it.itemCount > 0 }?.getItemAt(0) ?: return ""
    return (item.text ?: item.uri?.takeIf { it.scheme == "https" || it.scheme == "http" }?.toString()).toString()
        .takeIf { it != "null" }.orEmpty()
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AddContent(
    state: ImportState,
    onBack: () -> Unit,
    onPaste: () -> Unit,
    onLink: (String) -> Unit,
    onText: (String, String) -> Unit,
    onFiles: () -> Unit,
    outcomes: @Composable () -> Unit,
) {
    var link by rememberSaveable { mutableStateOf("") }
    var title by rememberSaveable { mutableStateOf("") }
    var text by rememberSaveable { mutableStateOf("") }
    var writing by rememberSaveable { mutableStateOf(false) }
    val idle = state.working == null
    val target = Modifier.fillMaxWidth().heightIn(min = 48.dp)

    Scaffold(topBar = {
        TopAppBar(
            title = { Text("Add to Library") },
            navigationIcon = {
                IconButton(onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
            },
        )
    }) { padding ->
        Column(
            Modifier.padding(padding).fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            outcomes()

            Button(onPaste, target, enabled = idle) {
                Icon(Icons.Outlined.ContentPaste, contentDescription = null, Modifier.padding(end = 8.dp))
                Text("Paste a link or text")
            }

            SectionTitle("Link or podcast")
            Explanation("An article, a PDF, a podcast episode or show, a Google Doc, or a friend's share link.")
            val submit = { if (link.isNotBlank() && idle) onLink(link) }
            OutlinedTextField(
                link, { link = it }, Modifier.fillMaxWidth(), singleLine = true, label = { Text("Web address") },
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
                keyboardActions = KeyboardActions(onGo = { submit() }),
            )
            OutlinedButton(submit, target, enabled = idle && link.isNotBlank()) { Text("Add link") }

            SectionTitle("Files")
            Explanation(
                "PDF, EPUB, Word, Markdown, text, transcripts and audio. A Margins packet (.spokenmargins) can be chosen here too.",
            )
            OutlinedButton(onFiles, target, enabled = idle) {
                Icon(Icons.Outlined.FolderOpen, contentDescription = null, Modifier.padding(end = 8.dp))
                Text("Choose files")
            }

            SectionTitle("Text")
            if (writing) {
                OutlinedTextField(title, { title = it }, Modifier.fillMaxWidth(), singleLine = true, label = { Text("Title (optional)") })
                OutlinedTextField(text, { text = it }, Modifier.fillMaxWidth(), label = { Text("Text to read") }, minLines = 6, maxLines = 12)
                Button({ onText(title, text) }, target, enabled = idle && text.isNotBlank()) { Text("Add text") }
            } else {
                OutlinedButton({ writing = true }, target) { Text("Type or paste text") }
            }
        }
    }
}

@Composable
private fun SectionTitle(text: String) =
    Text(text, Modifier.padding(top = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge)

@Composable
private fun Explanation(text: String) =
    Text(text, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
