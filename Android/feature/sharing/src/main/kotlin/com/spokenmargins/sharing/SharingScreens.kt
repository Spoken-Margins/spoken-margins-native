package com.spokenmargins.sharing

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedButton
import com.spokenmargins.contracts.LinkConsent
import com.spokenmargins.contracts.SentLink
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshots.SnapshotStateMap
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.ShareChoice
import com.spokenmargins.contracts.ShareInfo
import com.spokenmargins.contracts.ShareRequest
import com.spokenmargins.contracts.ShareableMargin
import com.spokenmargins.contracts.SharingException
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import java.io.File

/** Choosing what goes to a friend. [marginIds] starts just those ticked; empty takes the usual choice. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ShareScreen(services: Services, navigator: Navigator, itemId: String, marginIds: List<String>) {
    var info by remember(itemId) { mutableStateOf<ShareInfo?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    var name by rememberSaveable { mutableStateOf("") }
    var includeText by rememberSaveable { mutableStateOf(false) }
    var sending by remember { mutableStateOf(false) }
    var friends by rememberSaveable { mutableStateOf(false) }
    // Saved, so turning the phone keeps the ticks and what was typed.
    val included = rememberSaveable(itemId, saver = mapSaver<Boolean>()) { mutableStateMapOf() }
    val words = rememberSaveable(itemId, saver = mapSaver<String>()) { mutableStateMapOf() }
    val voice = rememberSaveable(itemId, saver = mapSaver<Boolean>()) { mutableStateMapOf() }
    var consent by remember { mutableStateOf<LinkConsent?>(null) }
    var links by remember(itemId) { mutableStateOf(emptyList<SentLink>()) }
    var stopping by remember(itemId) { mutableStateOf<SentLink?>(null) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    LaunchedEffect(itemId) {
        if (name.isEmpty()) name = services.settings.settings.first().displayName.orEmpty()
        try {
            info = services.sharing.shareInfo(itemId).also { loaded ->
                for (margin in loaded.margins) {
                    if (margin.id !in included) included[margin.id] = if (marginIds.isEmpty()) margin.included else margin.id in marginIds
                }
            }
        } catch (error: SharingException) {
            message = error.message
        }
    }

    LaunchedEffect(itemId) {
        if (services.sharing.canCreateLinks) links = runCatching { services.sharing.sentLinks(itemId) }.getOrDefault(emptyList())
    }

    // After the load, so coming back keeps the ticks and edits.
    if (friends) return SharingSettingsScreen(services, onBack = { friends = false })

    val chosen = info?.margins?.filter { included[it.id] == true }.orEmpty()

    suspend fun request(): ShareRequest {
        val trimmed = name.trim().ifEmpty { null }
        services.settings.update { it.copy(displayName = trimmed) }
        return ShareRequest(itemId, chosen.map { ShareChoice(it.id, words[it.id], voice[it.id] ?: true) }, trimmed, includeText)
    }

    fun makeLink() = scope.launch {
        sending = true
        message = null
        try {
            val asked = services.sharing.linkConsent()
            if (!asked.agreed) {
                consent = asked
                return@launch
            }
            val made = services.sharing.createLink(request())
            message = made.notice
            if (!shareLink(context, made, "Margins on ${info?.itemTitle}")) message = "The link is made, but no app could take it: ${made.url}"
            links = services.sharing.sentLinks(itemId, ask = false)
        } catch (error: CancellationException) {
            throw error
        } catch (error: SharingException) {
            message = error.message
        } catch (error: Exception) {
            message = "The link couldn\u2019t be made. You can still send a file."
        } finally {
            sending = false
        }
    }

    fun send() = scope.launch {
        sending = true
        message = null
        try {
            val sent = services.sharing.export(request())
            message = sent.omission
            if (!shareFile(context, sent.path, "Margins on ${info?.itemTitle}")) message = "The file is made, but no app could take it."
        } catch (error: CancellationException) {
            throw error
        } catch (error: SharingException) {
            message = error.message
        } catch (error: Exception) {
            message = "The file couldn\u2019t be made. Nothing was sent."
        } finally {
            sending = false
        }
    }

    consent?.let { asked ->
        AlertDialog(
            onDismissRequest = { consent = null },
            title = { Text(asked.title) },
            text = { Text(asked.message, Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = {
                TextButton(onClick = {
                    consent = null
                    scope.launch {
                        try {
                            services.sharing.agreeToLinks()
                            makeLink()
                        } catch (error: SharingException) {
                            message = error.message
                        }
                    }
                }) { Text(asked.accept) }
            },
            dismissButton = { TextButton(onClick = { consent = null }) { Text(asked.decline) } },
        )
    }

    stopping?.let { link ->
        AlertDialog(
            onDismissRequest = { stopping = null },
            title = { Text("Stop this link?") },
            text = { Text(link.confirm) },
            confirmButton = {
                TextButton(onClick = {
                    stopping = null
                    scope.launch {
                        try {
                            message = services.sharing.stopLink(link.id)
                            links = services.sharing.sentLinks(itemId, ask = false)
                        } catch (error: SharingException) {
                            message = error.message
                        }
                    }
                }) { Text("Stop link") }
            },
            dismissButton = { TextButton(onClick = { stopping = null }) { Text("Keep it") } },
        )
    }

    Scaffold(
        topBar = {
            TopAppBar(title = { Text("Share Margins") }, navigationIcon = {
                IconButton(onClick = navigator::back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
            })
        },
        bottomBar = {
            Column(Modifier.imePadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                // A packet holds this many at most; say so before the file fails to be made.
                if (chosen.size > 50) Text("A file holds 50 Margins at most. Untick ${chosen.size - 50} and send the rest after.")
                message?.let {
                    Text(it, color = MarginTheme.colors.dangerText, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
                Button(onClick = { send() }, enabled = chosen.size in 1..50 && !sending, modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp)) {
                    Text(when {
                        sending -> "Making the file\u2026"
                        chosen.size == 1 -> "Send 1 Margin"
                        else -> "Send ${chosen.size} Margins"
                    })
                }
                if (services.sharing.canCreateLinks) OutlinedButton(
                    colors = outlined(),
                    onClick = { makeLink() }, enabled = chosen.size in 1..50 && !sending,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp),
                ) { Text("Share as a link") }
            }
        },
    ) { padding ->
        val loaded = info ?: return@Scaffold
        LazyColumn(Modifier.padding(padding).fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(loaded.itemTitle, style = MaterialTheme.typography.titleLarge)
                    if (loaded.margins.isEmpty()) Text("Nothing to share yet. Add a Margin while you listen, then come back.")
                    else OutlinedTextField(
                        name, { name = it.take(80) }, Modifier.fillMaxWidth(),
                        label = { Text("Your name") }, supportingText = { Text("Your friend sees it with your Margins.") }, singleLine = true,
                    )
                    if (loaded.canIncludeText) Row(
                        Modifier.fillMaxWidth().toggleable(includeText, role = Role.Switch) { includeText = it },
                        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text("Include the text", style = MaterialTheme.typography.titleMedium)
                            Text("This has no link. Turn on if you have the right to share it; otherwise your friend needs their own copy.",
                                color = MarginTheme.colors.secondaryText)
                        }
                        Switch(includeText, onCheckedChange = null)
                    }
                }
            }
            items(loaded.margins, key = { it.id }) { margin ->
                MarginChoice(
                    margin, included[margin.id] == true, words[margin.id] ?: margin.text, voice[margin.id] ?: true,
                    onIncluded = { included[margin.id] = it }, onWords = { words[margin.id] = it }, onVoice = { voice[margin.id] = it },
                )
            }
            item {
                TextButton(onClick = { friends = true }, Modifier.heightIn(min = 48.dp)) { Text("Friends, backup and hidden senders") }
            }
            // Last on the page: these rows arrive on their own, so they must push no control.
            if (links.isNotEmpty()) item { Text("Links you sent", style = MaterialTheme.typography.titleMedium) }
            items(links, key = { "link-" + it.id }) { link ->
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(link.headline)
                        Text(link.detail, color = MarginTheme.colors.secondaryText)
                    }
                    if (link.canStop) TextButton(
                        onClick = { stopping = link },
                        Modifier.heightIn(min = 48.dp),
                    ) { Text("Stop link") }
                }
            }
        }
    }
}

private fun <T : Any> mapSaver() = listSaver<SnapshotStateMap<String, T>, Any>(
    save = { map -> map.entries.flatMap { listOf(it.key, it.value) } },
    restore = { saved ->
        @Suppress("UNCHECKED_CAST")
        mutableStateMapOf<String, T>().apply { saved.chunked(2).forEach { put(it[0] as String, it[1] as T) } }
    },
)

@Composable
private fun MarginChoice(
    margin: ShareableMargin, included: Boolean, words: String, sendVoice: Boolean,
    onIncluded: (Boolean) -> Unit, onWords: (String) -> Unit, onVoice: (Boolean) -> Unit,
) {
    Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(contentColor = MarginTheme.colors.text)) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val place = margin.mediaTimeMs?.let { "At " + clock(it) } ?: "In the text"
            Row(
                Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(included, role = Role.Checkbox, onValueChange = onIncluded),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Checkbox(included, onCheckedChange = null)
                Text(if (included) "$place \u00B7 included" else "$place \u00B7 left out", style = MaterialTheme.typography.labelLarge)
            }
            if (!included) Text(words.ifEmpty { "No words yet" }, color = MarginTheme.colors.secondaryText)
            else {
                OutlinedTextField(
                    words, onWords, Modifier.fillMaxWidth().semantics { contentDescription = "Words sent for the Margin $place" },
                    placeholder = { Text("No words yet. A recording goes with its time and title.") },
                )
                val recorded = margin.audioPath?.let { remember(it) { File(it).isFile } }
                if (recorded == false) Text("Recording not found, so this sends the words only.", color = MarginTheme.colors.dangerText)
                if (recorded == true) Row(
                    Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(sendVoice, role = Role.Switch, onValueChange = onVoice),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text(if (sendVoice) "Sends your recording and the words" else "Sends the words only", Modifier.weight(1f))
                    Switch(sendVoice, onCheckedChange = null)
                }
            }
        }
    }
}
