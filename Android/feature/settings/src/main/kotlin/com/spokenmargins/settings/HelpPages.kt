package com.spokenmargins.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SettingsRules
import kotlinx.coroutines.launch

private val HelpSections = listOf(
    "Margins" to listOf(
        "While something plays, tap Record a Margin and say what you’re thinking, or tap the pencil to write it. The Margin stays at the point you were hearing.",
        "Say “stop margin” or “end margin” when you’re done. Pauses never end a Margin.",
        "Open the Margins tab and tap a Margin to hear its recording or read it.",
    ),
    "Adding things" to listOf(
        "Share a page from your browser: tap Share, then Spoken Margins.",
        "In the Library, add a link, paste text, or pick a PDF or document. A scanned PDF is read on your phone, which takes longer and can get words wrong. Only English scans are read well.",
        "For a podcast, follow the show under Following, or paste a link to one episode.",
    ),
    "Share and export" to listOf(
        "Share sends your Margins to a friend, who hears each one at the right moment in their own copy.",
        "Export takes your Margins out as Markdown or JSON, for yourself or your tools.",
    ),
)

@Composable
internal fun HelpPage(services: Services, rules: SettingsRules?, back: () -> Unit) = Page("Help & Diagnostics", back) {
    val context = LocalContext.current
    val uris = LocalUriHandler.current
    val scope = rememberCoroutineScope()
    var preparing by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }

    Group(
        note = "App state and counts, as a file for a bug report. It holds no Margin text, titles, recordings or audio, and it goes only where you send it.",
    ) {
        ActionRow(
            if (preparing) "Preparing diagnostics…" else "Share diagnostics", icon = Icons.Outlined.Share, opens = false, enabled = !preparing,
        ) {
            preparing = true
            problem = null
            scope.launch {
                runCatching {
                    val state = services.player.state.value
                    val path = services.settings.diagnostics(
                        mapOf("voice" to (services.narration.selected.value?.engine?.name ?: "none")),
                        if (state.playing) "playing" else "idle",
                    )
                    shareFile(context, path, "application/json")
                }.onFailure { problem = "Couldn't make the file. ${it.message.orEmpty()}" }
                preparing = false
            }
        }
    }
    problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
    for ((title, lines) in HelpSections) Group(title) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) { for (line in lines) Text(line) }
    }
    val topics = rules?.friendHelp.orEmpty()
    if (topics.isNotEmpty()) Group("A friend sent you Margins") {
        var open by rememberSaveable { mutableStateOf<String?>(null) }
        topics.forEachIndexed { index, topic ->
            if (index > 0) Divide()
            ActionRow(topic.question, detail = topic.answer.takeIf { open == topic.question }, opens = false, expanded = open == topic.question) {
                open = if (open == topic.question) null else topic.question
            }
        }
    }
    Group { ActionRow("Support") { uris.openUri(Links.SUPPORT) } }
}
