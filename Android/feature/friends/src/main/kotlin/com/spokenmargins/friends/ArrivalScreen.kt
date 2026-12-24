package com.spokenmargins.friends

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.AddedMap
import com.spokenmargins.contracts.FriendLayer
import com.spokenmargins.contracts.FriendMargin
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.PacketPreview
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SharingException
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private sealed interface Arrival {
    data object Opening : Arrival
    data class Arrived(val layer: FriendLayer, val margins: List<FriendMargin>) : Arrival
    data class NeedsCopy(val preview: PacketPreview, val why: String) : Arrival
    data class Failed(val message: String, val canRetry: Boolean) : Arrival
    data class Restored(val summary: String) : Arrival
    data class MapOffer(val preview: PacketPreview, val chosenItem: String?) : Arrival
    data class MapAdded(val map: AddedMap) : Arrival
}

/**
 * A friend's file or link, from tap to hearing them. As on iPhone it goes straight in unless only the listener can
 * finish it: their own copy of the source, or a shared map.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ArrivalScreen(services: Services, navigator: Navigator, packetPath: String) {
    var state by remember(packetPath) { mutableStateOf<Arrival>(Arrival.Opening) }
    var attempt by remember { mutableIntStateOf(0) }
    var chosenItem by remember(packetPath) { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    LaunchedEffect(packetPath, attempt) {
        state = Arrival.Opening
        state = open(services, packetPath, chosenItem)
    }

    Scaffold(topBar = {
        TopAppBar(
            title = {},
            navigationIcon = {
                IconButton(onClick = navigator::back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
            },
            actions = { (state as? Arrival.Arrived)?.let { LayerMenu(services, it.layer, onGone = navigator::back) } },
        )
    }) { padding ->
        Box(Modifier.padding(padding).fillMaxSize()) {
            when (val now = state) {
                Arrival.Opening -> Column(
                    Modifier.align(Alignment.Center).semantics { liveRegion = LiveRegionMode.Polite },
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    CircularProgressIndicator()
                    Spacer(Modifier.height(16.dp))
                    Text("Opening your friend\u2019s Margins\u2026", style = MaterialTheme.typography.bodyLarge)
                }
                is Arrival.Arrived -> Arrived(services, navigator, now)
                is Arrival.NeedsCopy -> NeedsCopy(services, navigator, now) { item ->
                    chosenItem = item
                    attempt++
                }
                is Arrival.Failed -> Message(now.message) {
                    if (now.canRetry) Button(onClick = { attempt++ }) { Text("Try Again") }
                    // A backup `.zip` arrives the same way a friend's file does, with nothing to say which it is.
                    if (now.message.startsWith("This file")) OutlinedButton(colors = outlined(), onClick = {
                        state = Arrival.Opening
                        scope.launch { state = restore(services, packetPath) }
                    }) { Text("Open as a Margins backup") }
                    TextButton(onClick = navigator::back) { Text("Close") }
                }
                is Arrival.Restored -> Message(now.summary) { Button(onClick = navigator::back) { Text("Done") } }
                is Arrival.MapOffer -> Message(mapOffer(now.preview)) {
                    Button(onClick = {
                        state = Arrival.Opening
                        scope.launch { state = addMap(services, now) }
                    }) { Text(if (now.preview.replacesMap && now.chosenItem == null) "Replace my Listening Map" else "Add the Listening Map") }
                    TextButton(onClick = navigator::back) { Text("Not now") }
                }
                is Arrival.MapAdded -> Message(now.map.message) {
                    Button(onClick = { navigator.openItem(now.map.itemId) }) { Text("Open the item") }
                    TextButton(onClick = navigator::back) { Text("Done") }
                }
            }
        }
    }
}

private suspend fun open(services: Services, path: String, chosenItem: String?): Arrival = try {
    val preview = services.sharing.preview(path)
    when {
        // A map changes the listener's chapters, so it waits for their tap. With no copy to find or fetch, they choose.
        preview.needs == "map" ->
            if (chosenItem == null && preview.matchingItemId == null && preview.canonicalURL == null) Arrival.NeedsCopy(preview, "")
            else Arrival.MapOffer(preview, chosenItem)
        preview.needs == "ownCopy" && chosenItem == null && preview.alreadyInItemId == null -> Arrival.NeedsCopy(preview, "")
        else -> try {
            val layer = services.sharing.accept(preview.path, chosenItem)
            Arrival.Arrived(layer, services.sharing.layerMargins(layer.id))
        } catch (error: SharingException) {
            if (error.code == "needs_item" || error.code == "fileDoesNotMatchLibrary") Arrival.NeedsCopy(preview, error.message.orEmpty())
            else Arrival.Failed(error.message.orEmpty(), error.code == "offline" || error.code == "serverProblem")
        }
    }
} catch (error: CancellationException) {
    throw error
} catch (error: SharingException) {
    Arrival.Failed(error.message.orEmpty(), error.code == "offline" || error.code == "serverProblem")
} catch (error: Exception) {
    Arrival.Failed("These Margins couldn\u2019t be opened. Nothing was changed.", true)
}

private fun mapOffer(preview: PacketPreview): String {
    val chapters = if (preview.chapterCount == 1) "1 chapter" else "${preview.chapterCount} chapters"
    return "${preview.senderName ?: "A friend"} shared a Listening Map for \u201C${preview.itemTitle}\u201D: $chapters. There are no Margins in it."
}

private suspend fun addMap(services: Services, offer: Arrival.MapOffer): Arrival = try {
    Arrival.MapAdded(services.sharing.acceptMap(offer.preview.path, offer.chosenItem))
} catch (error: CancellationException) {
    throw error
} catch (error: SharingException) {
    if (error.code == "needs_item") Arrival.NeedsCopy(offer.preview, error.message.orEmpty())
    else Arrival.Failed(error.message.orEmpty(), false)
}

private suspend fun restore(services: Services, path: String): Arrival = try {
    Arrival.Restored(services.sharing.restore(path))
} catch (error: CancellationException) {
    throw error
} catch (error: SharingException) {
    Arrival.Failed(error.message.orEmpty(), false)
} catch (error: Exception) {
    Arrival.Failed("This backup couldn\u2019t be read.", false)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Message(text: String, actions: @Composable () -> Unit) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item { Text(text, style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }) }
        item { FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) { actions() } }
    }
}

private fun from(name: String?) = "From ${name ?: "a friend"}"

private fun count(total: Int) = if (total == 1) "1 Margin" else "$total Margins"

@Composable
private fun Arrived(services: Services, navigator: Navigator, state: Arrival.Arrived) {
    val scope = rememberCoroutineScope()
    val layer = state.layer
    var problem by remember { mutableStateOf<String?>(null) }
    fun play() = scope.launch {
        try {
            services.player.play(layer.itemId)
            navigator.openNowPlaying()
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            problem = "This couldn\u2019t start playing. Open the item to try again."
        }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(from(layer.senderName), style = MaterialTheme.typography.headlineMedium)
                Text(layer.itemTitle, style = MaterialTheme.typography.titleMedium)
                Text(
                    if (layer.marginCount == 0 && layer.ownCopies > 0) "These are your own Margins, back in this file."
                    else count(layer.marginCount) + ", placed in your copy.",
                    color = MarginTheme.colors.secondaryText,
                )
                layer.problem?.let { Text(it, color = MarginTheme.colors.dangerText) }
                Button(onClick = { play() }, Modifier.fillMaxWidth().heightIn(min = 56.dp)) {
                    Icon(Icons.Outlined.PlayArrow, contentDescription = null)
                    Spacer(Modifier.width(8.dp))
                    Text("Listen with ${layer.senderName ?: "their"}${if (layer.senderName != null) "\u2019s" else ""} Margins")
                }
                OutlinedButton(colors = outlined(), onClick = { navigator.openItem(layer.itemId) }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                    Text("Open the item")
                }
                problem?.let { Text(it, color = MarginTheme.colors.dangerText, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }) }
            }
        }
        items(state.margins, key = { it.id }) { margin ->
            MarginCard(margin, onPlay = { services.player.playMargin(margin.id) }, onReply = { written ->
                navigator.openCapture(written, margin.id)
            })
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun MarginCard(margin: FriendMargin, onPlay: () -> Unit, onReply: (written: Boolean) -> Unit) {
    Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(contentColor = MarginTheme.colors.text)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val at = margin.mediaTimeMs?.takeIf { margin.charStart == null }?.let { clock(it) + " \u00B7 " }.orEmpty()
            Text(at + margin.placement, style = MaterialTheme.typography.labelLarge, color = MarginTheme.colors.secondaryText)
            margin.quote?.takeIf { margin.charStart != null }?.let {
                Text("\u201C$it\u201D", style = MaterialTheme.typography.bodyMedium, color = MarginTheme.colors.secondaryText)
            }
            Text(margin.text, style = MaterialTheme.typography.bodyLarge)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (margin.audioPath != null) OutlinedButton(colors = outlined(), onClick = onPlay) {
                    Icon(Icons.Outlined.PlayArrow, contentDescription = null, Modifier.size(18.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("Hear it" + (margin.durationMs?.let { " \u00B7 " + clock(it) } ?: ""))
                }
                TextButton(onClick = { onReply(false) }) { Text("Reply by voice") }
                TextButton(onClick = { onReply(true) }) { Text("Write a reply") }
            }
        }
    }
}

/** Remove, hide and report for one friend's Margins. */
@Composable
internal fun LayerMenu(services: Services, layer: FriendLayer, onGone: () -> Unit) {
    var open by remember { mutableStateOf(false) }
    var asking by remember { mutableStateOf<String?>(null) }
    var failed by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    Box {
        IconButton(onClick = { open = true }) { Icon(Icons.Outlined.MoreVert, contentDescription = "More about these Margins") }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(text = { Text("Remove these Margins") }, onClick = { open = false; asking = "remove" })
            if (layer.canHide) DropdownMenuItem(text = { Text("Hide this sender") }, onClick = { open = false; asking = "hide" })
            layer.reportURL?.let { url ->
                DropdownMenuItem(text = { Text("Report this link") }, onClick = {
                    open = false
                    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
                })
            }
        }
    }
    failed?.let {
        AlertDialog(
            onDismissRequest = { failed = null },
            title = { Text("Couldn\u2019t do that") },
            text = { Text(it) },
            confirmButton = { TextButton(onClick = { failed = null }) { Text("OK") } },
        )
    }
    asking?.let { what ->
        val hide = what == "hide"
        AlertDialog(
            onDismissRequest = { asking = null },
            title = { Text(if (hide) "Hide this sender?" else "Remove these Margins?") },
            text = {
                Text(
                    if (hide) "Their Margins will disappear from every list and from playback on this phone. Nothing is deleted, and you can show them again."
                    else "They leave your lists and playback. Open the file or link again to get them back."
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    asking = null
                    scope.launch {
                        try {
                            if (hide) services.sharing.hideSender(layer.id) else services.sharing.removeLayer(layer.id)
                            onGone()
                        } catch (error: CancellationException) {
                            throw error
                        } catch (error: Exception) {
                            failed = (error as? SharingException)?.message ?: "That didn\u2019t work. Nothing was changed."
                        }
                    }
                }) { Text(if (hide) "Hide" else "Remove") }
            },
            dismissButton = { TextButton(onClick = { asking = null }) { Text("Cancel") } },
        )
    }
}

/** The file doesn't carry the source: the listener picks their copy, or adds it first. */
@Composable
private fun NeedsCopy(services: Services, navigator: Navigator, state: Arrival.NeedsCopy, choose: (String) -> Unit) {
    val items by services.library.items.collectAsState(emptyList<LibraryItem>())
    val preview = state.preview
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(from(preview.senderName), style = MaterialTheme.typography.headlineMedium)
                Text(preview.itemTitle, style = MaterialTheme.typography.titleMedium)
                preview.showTitle?.let { Text(it, color = MarginTheme.colors.secondaryText) }
                Text(
                    (if (preview.needs == "map") "A Listening Map is waiting." else count(preview.marginCount) + " waiting.") +
                        " This file doesn\u2019t include the source, so add your own copy and choose it here.",
                )
                if (state.why.isNotEmpty()) Text(state.why, color = MarginTheme.colors.dangerText, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                Button(onClick = navigator::openAdd, Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text("Add it to your Library") }
                if (items.isNotEmpty()) Text("Or choose your copy", style = MaterialTheme.typography.titleMedium)
            }
        }
        // Likeliest first: titles that share a word with the friend's.
        val words = preview.itemTitle.lowercase().split(' ').filter { it.length > 3 }.toSet()
        items(items.sortedByDescending { item -> item.title.lowercase().split(' ').count { it in words } }, key = { it.id }) { item ->
            ListItem(
                headlineContent = { Text(item.title) },
                supportingContent = item.sourceTitle?.let { { Text(it) } },
                modifier = Modifier.clickable { choose(item.id) }.heightIn(min = 48.dp),
            )
        }
    }
}

/** Outlined buttons default to the grey of secondary text, which reads as switched off. */
@Composable
private fun outlined() = ButtonDefaults.outlinedButtonColors(contentColor = MarginTheme.colors.evergreen)
