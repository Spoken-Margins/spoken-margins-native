package com.spokenmargins.settings

import android.text.format.Formatter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SettingsRules
import com.spokenmargins.contracts.StorageReport

private const val GB = 1_000_000_000L

@Composable
internal fun StoragePage(
    services: Services, settings: AppSettings, rules: SettingsRules?, change: ((AppSettings) -> AppSettings) -> Unit, back: () -> Unit,
) = Page("Storage", back) {
    val context = LocalContext.current
    fun bytes(value: Long) = Formatter.formatShortFileSize(context, value)
    val scope = rememberCoroutineScope()
    val items by services.library.items.collectAsStateWithLifecycle(emptyList())
    val trash by services.library.trash.collectAsStateWithLifecycle(emptyList())
    val playing by services.player.state.collectAsStateWithLifecycle()
    var measured by remember { mutableIntStateOf(0) }
    val report by produceState(StorageReport(), measured, items, trash) { value = runCatching { services.settings.storage() }.getOrDefault(value) }
    var confirmClear by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<LibraryItem?>(null) }
    var emptying by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    fun act(work: suspend () -> Unit) {
        scope.attempt({ problem = "That didn’t work. $it" }, work)
    }

    // The episode being heard keeps its file.
    val downloads = items.filter { it.downloaded && it.id != playing.itemId }

    Group {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("${bytes(report.usedBytes)} used", style = MaterialTheme.typography.headlineSmall)
            LinearProgressIndicator(
                progress = { (report.usedBytes.toFloat() / (settings.storageLimitGB * GB)).coerceIn(0f, 1f) },
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Share of your storage budget used" },
            )
            Note("Kept: ${bytes(report.protectedBytes)}. Can be made again: ${bytes(report.reproducibleBytes)}.")
            if (report.usedBytes > settings.storageLimitGB * GB) Text(
                "Over your budget by ${bytes(report.usedBytes - settings.storageLimitGB * GB)}", color = MaterialTheme.colorScheme.error,
            )
        }
        Divide()
        ChoiceRow("Storage budget", rules?.storageBudgetsGB.orEmpty().map { it to "$it GB" }, settings.storageLimitGB) { limit ->
            change { it.copy(storageLimitGB = limit) }
        }
    }
    Group("Safe clear", note = "Removes downloaded episodes and temporary files. Your files, recordings and Margins stay.") {
        ActionRow(
            "Clear downloads and temporary files", opens = false, destructive = true,
            enabled = report.reproducibleBytes > 0 || downloads.isNotEmpty(),
        ) { confirmClear = true }
    }
    if (report.categories.isNotEmpty()) Group("By kind") {
        report.categories.forEachIndexed { index, category ->
            if (index > 0) Divide()
            Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(category.title, Modifier.weight(1f))
                Note(bytes(category.bytes))
            }
        }
    }
    Group("Recently deleted", note = "Anything here can be restored. Nothing is deleted automatically.") {
        if (trash.isEmpty()) Note("Nothing here.", Modifier.padding(16.dp))
        else {
            trash.forEachIndexed { index, item ->
                if (index > 0) Divide()
                Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 12.dp)) {
                    Text(item.title)
                    FlowRow {
                        TextButton(
                            { act { services.library.restore(listOf(item.id)) } },
                            Modifier.semantics { contentDescription = "Restore ${item.title}" },
                        ) { Text("Restore", Modifier.clearAndSetSemantics {}) }
                        TextButton({ deleting = item }, Modifier.semantics { contentDescription = "Delete ${item.title} for good" }) {
                            Text("Delete for good", Modifier.clearAndSetSemantics {}, color = MaterialTheme.colorScheme.error)
                        }
                    }
                }
            }
            Divide()
            ActionRow("Empty recently deleted", opens = false, destructive = true) { emptying = true }
        }
    }

    if (confirmClear) Confirm(
        "Clear downloads and temporary files?", "Episodes can be downloaded again. Nothing of yours is deleted.", "Clear",
        onDismiss = { confirmClear = false },
    ) {
        act {
            downloads.forEach { services.library.removeDownload(it.id) }
            services.settings.clearCache()
            measured++
        }
    }
    deleting?.let { item ->
        Confirm(
            "Delete for good?", "${item.title} and all of its sessions, Margins and transcripts will be deleted. This can't be undone.",
            "Delete for good", onDismiss = { deleting = null },
        ) { act { services.library.deleteForever(listOf(item.id)) } }
    }
    if (emptying) Confirm(
        "Empty recently deleted?",
        "Everything here (${trash.size}) and its sessions, Margins, transcripts and audio will be deleted. This can't be undone.",
        "Delete all", onDismiss = { emptying = false },
    ) { act { services.library.deleteForever(trash.map { it.id }) } }
    problem?.let { Problem(it) { problem = null } }
}
