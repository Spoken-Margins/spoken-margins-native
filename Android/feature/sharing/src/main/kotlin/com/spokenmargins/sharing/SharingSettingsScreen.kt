package com.spokenmargins.sharing

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.FriendLayer
import com.spokenmargins.contracts.HiddenSender
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SharingException
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.io.File

/** Friends' Margins, hidden senders, and backing them all up. Settings can show this too. */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun SharingSettingsScreen(services: Services, onBack: () -> Unit) {
    val layers by services.sharing.layers.collectAsState(emptyList<FriendLayer>())
    val hidden by services.sharing.hiddenSenders.collectAsState(emptyList<HiddenSender>())
    var message by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    BackHandler(onBack = onBack)

    fun work(run: suspend () -> String?) = scope.launch {
        busy = true
        message = null
        try {
            message = run()
        } catch (error: CancellationException) {
            throw error
        } catch (error: SharingException) {
            message = error.message
        } catch (error: Exception) {
            message = "That didn\u2019t work. Nothing was changed."
        } finally {
            busy = false
        }
    }

    val pickBackup = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) work { services.sharing.restore(uri.toString()) }
    }

    Scaffold(topBar = {
        TopAppBar(title = { Text("Friends and backup") }, navigationIcon = {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
        })
    }) { padding ->
        LazyColumn(Modifier.padding(padding).fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item { Heading("Backup") }
            item {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("A backup holds your Margins and their recordings, and the text of anything that has no link.",
                        color = MarginTheme.colors.secondaryText)
                    Button(enabled = !busy, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp), onClick = {
                        work {
                            val path = services.sharing.backup() ?: return@work "There are no Margins to back up yet."
                            // Beside the file, what it couldn't hold (`backupNote` in core:data).
                            val left = File("$path.note").takeIf { it.isFile }?.readText()
                            if (shareFile(context, path, "Spoken Margins backup")) left
                            else listOfNotNull("The backup is made, but no app could take it.", left).joinToString(" ")
                        }
                    }) { Text("Back up all Margins") }
                    OutlinedButton(colors = outlined(), enabled = !busy, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp), onClick = {
                        pickBackup.launch(arrayOf("application/zip", "application/octet-stream"))
                    }) { Text("Restore from a backup") }
                    if (busy) Text("Working\u2026")
                    message?.let { Text(it, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }) }
                }
            }
            item { Heading("From friends") }
            if (layers.isEmpty()) item { Text("Nothing from friends yet. Open a file or link they send you.") }
            items(layers, key = { it.id }) { layer ->
                Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(contentColor = MarginTheme.colors.text)) {
                    Column(Modifier.padding(12.dp)) {
                        Text("From ${layer.senderName ?: "a friend"}", style = MaterialTheme.typography.titleMedium)
                        Text(layer.itemTitle)
                        Text(if (layer.marginCount == 1) "1 Margin" else "${layer.marginCount} Margins", color = MarginTheme.colors.secondaryText)
                        FlowRow {
                            TextButton(onClick = { work { services.sharing.removeLayer(layer.id); "Removed. Open the file or link again to get them back." } }) { Text("Remove") }
                            if (layer.canHide) TextButton(onClick = { work { services.sharing.hideSender(layer.id); "Hidden. Nothing was deleted." } }) { Text("Hide sender") }
                            layer.reportURL?.let { url ->
                                TextButton(onClick = { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) } }) { Text("Report link") }
                            }
                        }
                    }
                }
            }
            if (hidden.isNotEmpty()) item { Heading("Hidden senders") }
            items(hidden, key = { it.senderId }) { sender ->
                Column {
                    Text(sender.name)
                    TextButton(onClick = { work { services.sharing.unhideSender(sender.senderId); null } }) { Text("Show again") }
                }
            }
        }
    }
}

@Composable
private fun Heading(text: String) = Text(text, style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { heading() })

/** Outlined buttons default to the grey of secondary text, which reads as switched off. */
@Composable
internal fun outlined() = ButtonDefaults.outlinedButtonColors(contentColor = MarginTheme.colors.evergreen)
