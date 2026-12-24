package com.spokenmargins.margins

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.Alignment
import androidx.compose.material3.Switch
import androidx.compose.material3.Card
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Reply
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.outlined.FindInPage
import androidx.compose.material.icons.outlined.IosShare
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.design.MarginTheme
import java.time.Instant

/** One Margin: its words, the conversation it belongs to, and what can be done with it. */
@Composable
fun MarginScreen(services: Services, navigator: Navigator, marginId: String) {
    val all by remember(services) { services.margins.all }.collectAsState(null)
    val items by services.library.items.collectAsState(emptyList())
    val player by services.player.state.collectAsState()
    val actions = rememberActions()
    val context = LocalContext.current
    val exporter = rememberExporter(services)
    var deleted by rememberSaveable(marginId) { mutableStateOf(false) }
    var confirmDelete by rememberSaveable { mutableStateOf(false) }
    var editing by rememberSaveable { mutableStateOf<String?>(null) }
    var copied by remember { mutableStateOf(false) }
    val margin = all?.find { it.id == marginId }

    // Opening a friend's written Margin is meeting it; a spoken one is heard when it plays (#3427).
    LaunchedEffect(margin?.id) {
        if (margin != null && margin.isFriends && !margin.heard && !margin.isSpoken) attempt { services.margins.markHeard(margin.id) }
    }
    DisposableEffect(marginId) {
        onDispose { if (services.player.state.value.playingMarginId == marginId) services.player.stopMargin() }
    }

    Column(Modifier.fillMaxSize()) {
        ScreenBar(if (margin?.isFriends == true) "Shared Margin" else "Margin", navigator::back)
        if (margin == null) {
            Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                when {
                    deleted -> {
                        Text("Margin deleted.", Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                        Button(onClick = { actions.run { services.margins.undoDelete(marginId); deleted = false } }, Modifier.touchTarget) {
                            Text("Undo")
                        }
                        TextButton(onClick = navigator::back, Modifier.touchTarget) { Text("Done") }
                    }
                    all != null -> Text("This Margin is no longer on this phone.")
                }
                actions.problem?.let { Text(it, Modifier.semantics { liveRegion = LiveRegionMode.Assertive }) }
            }
            return@Column
        }
        val item = items.find { it.id == margin.itemId }
        val title = item?.title ?: margin.itemTitle.ifBlank { "Untitled" }
        val chapters by produceState(emptyList<com.spokenmargins.contracts.Chapter>(), margin.itemId) {
            value = runCatching { services.library.chapters(margin.itemId) }.getOrDefault(emptyList())
        }
        val surrounding by produceState<String?>(null, margin.id) {
            value = margin.context ?: margin.place.charStart?.let { start ->
                runCatching { services.library.text(margin.itemId) }.getOrNull()?.let { text ->
                    text.blocks.find { start >= it.start && start < it.end }
                        ?.let { text.text.substring(it.start.coerceAtMost(text.text.length), it.end.coerceAtMost(text.text.length)) }
                }
            } ?: margin.place.quote
        }
        val thread = threadOf(margin.id, all.orEmpty().filter { it.itemId == margin.itemId })
        val parent = all?.find { it.id == margin.replyToId }

        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (margin.isFriends) Text("Shared · ${friendName(margin.senderName)}", style = MaterialTheme.typography.labelLarge)
            SelectionContainer {
                Text(words(margin), style = MaterialTheme.typography.titleLarge.copy(fontFamily = FontFamily.Serif))
            }
            Text("${if (margin.isSpoken) "Voice Margin" else if (margin.isBareMark) "Mark" else "Written Margin"} · $title", color = MarginTheme.colors.secondaryText)
            Text(placeLine(margin, item?.textCharacterCount, chapterAt(chapters, margin), Instant.now()), color = MarginTheme.colors.secondaryText)

            if (margin.isSpoken && margin.transcriptFailed && margin.text.isNullOrBlank()) {
                Action("Retry transcription", Icons.Outlined.Refresh) { actions.run { services.margins.retryTranscription(margin.id) } }
            }
            // The words with fillers and false starts taken out, offered once; the words heard are kept either way.
            var proposal by remember(margin.id) { mutableStateOf<String?>(null) }
            LaunchedEffect(margin.id, margin.text, margin.transcribing) {
                proposal = if (margin.isSpoken && !margin.isFriends && !margin.transcribing)
                    runCatching { services.margins.tidyProposal(margin.id) }.getOrNull() else null
            }
            proposal?.let { tidy ->
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Tidier words", style = MaterialTheme.typography.titleSmall)
                        Text(tidy, fontFamily = FontFamily.Serif)
                        Button(onClick = { proposal = null; actions.run { services.margins.useTidy(margin.id, tidy) } }, Modifier.touchTarget) {
                            Text("Use these words")
                        }
                        TextButton(onClick = { proposal = null; actions.run { services.margins.useTidy(margin.id, null) } }, Modifier.touchTarget) {
                            Text("Keep the original")
                        }
                    }
                }
            }
            // A friend's written Margin: the listener says whether the phone's voice reads it (#3427).
            if (margin.isFriends && !margin.isSpoken) {
                Row(Modifier.fillMaxWidth().toggleable(margin.readAloud, role = Role.Switch) { on ->
                    actions.run { services.margins.setReadAloud(margin.id, on) }
                }.touchTarget, verticalAlignment = Alignment.CenterVertically) {
                    Text("Read this aloud", Modifier.weight(1f))
                    Switch(checked = margin.readAloud, onCheckedChange = null)
                }
            }

            if (margin.replyToId != null) {
                Heading("Replying to")
                if (parent != null) {
                    val whose = if (parent.isFriends) "${friendName(parent.senderName)}'s" else "Your"
                    Text("$whose Margin at ${placeWords(parent.place, item?.textCharacterCount)}", style = MaterialTheme.typography.titleSmall)
                    Text(words(parent), fontFamily = FontFamily.Serif, color = MarginTheme.colors.secondaryText)
                    Action("Hear what it answers", Icons.Outlined.PlayArrow) { services.player.playMargin(parent.id) }
                } else {
                    Text(MISSING_PARENT_NOTE, color = MarginTheme.colors.secondaryText)
                }
            }
            val replies = thread.filter { it.margin.id != margin.id && it.margin.replyToId == margin.id }
            if (replies.isNotEmpty()) {
                Heading(if (replies.size == 1) "1 reply" else "${replies.size} replies")
                for (reply in replies) {
                    TextButton(onClick = { navigator.openMargin(reply.margin.id) }, Modifier.fillMaxWidth().touchTarget) {
                        Column(Modifier.fillMaxWidth()) {
                            Text(if (reply.margin.isFriends) friendName(reply.margin.senderName) else "You")
                            Text(words(reply.margin), fontFamily = FontFamily.Serif, color = MarginTheme.colors.text)
                        }
                    }
                }
            }
            surrounding?.takeIf { it.isNotBlank() }?.let {
                Heading("In the source")
                Text(it, fontFamily = FontFamily.Serif)
            }

            actions.problem?.let { Text(it, Modifier.semantics { liveRegion = LiveRegionMode.Assertive }) }
            HorizontalDivider()
            val playing = player.playingMarginId == margin.id
            if (margin.isSpoken) {
                val label = if (playing) "Stop playing" else if (margin.isFriends) "Play their recording" else "Hear my recording"
                Action(label, if (playing) Icons.Outlined.Stop else Icons.Outlined.PlayArrow) {
                    if (playing) services.player.stopMargin() else {
                        services.player.playMargin(margin.id)
                        if (margin.isFriends && !margin.heard) actions.run { services.margins.markHeard(margin.id) }
                    }
                }
            }
            if (!margin.isFriends) {
                Action(if (margin.starred) "Starred" else "Star", if (margin.starred) Icons.Filled.Star else Icons.Outlined.StarBorder) {
                    actions.run { services.margins.setStarred(margin.id, !margin.starred) }
                }
            }
            if (margin.hasPlace && !margin.isBareMark) {
                Action("Reply", Icons.Outlined.Mic) { navigator.openCapture(replyToId = margin.id) }
                Action("Reply in writing", Icons.Outlined.EditNote) { navigator.openCapture(written = true, replyToId = margin.id) }
            }
            Action(if (copied) "Copied" else "Copy with context", Icons.Outlined.ContentCopy) {
                copyToClipboard(context, copyText(margin, title, item?.textCharacterCount))
                copied = true
            }
            if (!margin.isFriends) {
                if (margin.hasPlace && !margin.isBareMark) Action("Share this Margin", Icons.Outlined.IosShare) { navigator.openShare(margin.itemId, listOf(margin.id)) }
                if (!margin.transcribing) Action(if (margin.isSpoken) "Correct the words" else if (margin.isBareMark) "Write on it" else "Edit", Icons.Outlined.Edit) {
                    editing = margin.text.orEmpty()
                }
            }
            if (!margin.isFriends && !margin.isBareMark && !margin.transcribing) {
                Action("Export this Margin", Icons.Outlined.Description) { exporter.margin(margin.id) }
                exporter.error?.let { Text(it, Modifier.semantics { liveRegion = LiveRegionMode.Assertive }) }
            }
            if (item != null) Action("Open the source", Icons.Outlined.FindInPage) { navigator.openItem(margin.itemId) }
            if (margin.isFriends) {
                Action("Hide this Margin", Icons.Outlined.VisibilityOff) { confirmDelete = true }
                Text("We can't prove who sent this.", style = MaterialTheme.typography.bodySmall, color = MarginTheme.colors.secondaryText)
            } else {
                Action("Delete Margin", Icons.Outlined.Delete) { confirmDelete = true }
            }
        }
        val moment = momentOf(margin)
        if (moment != null && item != null) {
            Button(onClick = {
                actions.run {
                    services.player.play(margin.itemId, moment)
                    navigator.openNowPlaying()
                }
            }, Modifier.fillMaxWidth().padding(20.dp).touchTarget) { Text("Go to this moment in the source") }
        }

        if (confirmDelete) AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text(if (margin.isFriends) "Hide this Margin?" else "Delete this Margin?") },
            text = { Text(if (margin.isFriends) "Hides it on this phone only." else "You can undo this straight after.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmDelete = false
                    // Said to be gone only once it is.
                    actions.run { services.margins.delete(margin.id); deleted = true }
                }) { Text(if (margin.isFriends) "Hide" else "Delete") }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancel") } },
        )
        editing?.let { text ->
            AlertDialog(
                onDismissRequest = { editing = null },
                title = { Text(if (margin.isSpoken) "Correct the words" else if (margin.isBareMark) "Write on it" else "Edit Margin") },
                text = { OutlinedTextField(text, { editing = it }, Modifier.fillMaxWidth(), minLines = 3) },
                confirmButton = {
                    TextButton(enabled = text.isNotBlank(), onClick = {
                        editing = null
                        actions.run { services.margins.editText(margin.id, text.trim()) }
                    }) { Text("Save") }
                },
                dismissButton = { TextButton(onClick = { editing = null }) { Text("Cancel") } },
            )
        }
    }
}

@Composable
private fun Heading(text: String) {
    Text(text, Modifier.padding(top = 12.dp).semantics { heading() }, style = MaterialTheme.typography.titleMedium)
}

@Composable
private fun Action(label: String, icon: ImageVector, onClick: () -> Unit) {
    FilledTonalButton(onClick, Modifier.fillMaxWidth().touchTarget, shape = MaterialTheme.shapes.extraSmall,
        colors = ButtonDefaults.filledTonalButtonColors(contentColor = MarginTheme.colors.evergreen)) {
        Icon(icon, contentDescription = null)
        Text(label, Modifier.weight(1f).padding(start = 12.dp))
    }
}
