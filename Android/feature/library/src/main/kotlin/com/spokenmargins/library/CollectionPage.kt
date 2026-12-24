package com.spokenmargins.library

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Collections
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.RadioButton
import androidx.compose.material3.TextButton
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.design.MarginTheme

private suspend fun play(services: Services, group: CollectionRow) {
    val next = group.next ?: return
    services.player.setQueue(group.queue)
    services.player.play(next.id)
}

@Composable
internal fun CollectionListRow(group: CollectionRow, actions: Actions, open: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClickLabel = "Open collection", onClick = open).padding(horizontal = 16.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(Icons.Outlined.Collections, null, Modifier.size(32.dp), tint = MarginTheme.colors.evergreen)
        Column(Modifier.weight(1f)) {
            Text(group.collection.name, style = MaterialTheme.typography.titleMedium)
            Text("Collection · ${group.detail}", color = MarginTheme.colors.secondaryText, style = MaterialTheme.typography.bodyMedium)
        }
    }
}

@Composable
private fun AssignmentDialog(group: CollectionRow, choose: (String?) -> Unit, dismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text("Which one is the assignment?") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                val options = group.members.map { it.id to it.item.title } + (null to "No assignment")
                for ((id, title) in options) {
                    val picked = group.assignment?.id == id
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 48.dp).selectable(picked, role = Role.RadioButton) { dismiss(); choose(id) },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(picked, null)
                        Text(title, Modifier.padding(start = 12.dp))
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = dismiss) { Text("Cancel") } },
    )
}

@Composable
internal fun CollectionPage(
    services: Services,
    navigator: Navigator,
    actions: Actions,
    group: CollectionRow,
    base: RowContext,
    queue: List<String>,
    addTo: (List<String>) -> Unit,
    back: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var assigning by remember { mutableStateOf(false) }
    val collection = group.collection
    Column(Modifier.fillMaxSize()) {
        Bar(collection.name, back) {
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, "Collection options") }
                ActionMenu(menu, { menu = false }, listOf(
                    MenuAction("Rename…") { renaming = true },
                    MenuAction("Choose the assignment…", enabled = group.members.size > 1) { assigning = true },
                    MenuAction("Delete collection…", destructive = true) { deleting = true },
                ))
            }
        }
        LazyColumn(Modifier.fillMaxSize()) {
            item {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(group.detail, color = MarginTheme.colors.secondaryText)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Button(onClick = { actions.run { play(services, group) } }, enabled = group.members.isNotEmpty()) {
                            Icon(Icons.Outlined.PlayArrow, null)
                            Text(group.playTitle)
                        }
                        OutlinedButton(
                            onClick = { actions.queueAppend(group.members.filterNot { it.item.finished }.map { it.id }) },
                            enabled = group.members.any { !it.item.finished },
                        ) { Text("Add to queue") }
                    }
                    if (group.members.isEmpty()) Text("Nothing here yet. In the Library, long-press an item, then Add to collection.")
                }
            }
            itemsIndexed(group.members, key = { _, row -> row.id }) { index, row ->
                fun remove() = actions.saveCollection(collection.id, collection.name, collection.itemIds - row.id)
                fun move(by: Int) {
                    val ids = collection.itemIds.toMutableList()
                    val other = group.members.getOrNull(index + by)?.id ?: return
                    val a = ids.indexOf(row.id)
                    val b = ids.indexOf(other)
                    ids[a] = other
                    ids[b] = row.id
                    actions.saveCollection(collection.id, collection.name, ids)
                }
                val rowMenu = listOf(
                    MenuAction("Move up", enabled = index > if (group.assignment != null) 1 else 0) { move(-1) },
                    MenuAction("Move down", enabled = index < group.members.lastIndex && row != group.assignment) { move(1) },
                    MenuAction("Remove from collection") { remove() },
                ) + rowActions(row, row.id in queue, actions) { addTo(listOf(row.id)) }
                group.caption(index)?.let { caption ->
                    Text(caption, Modifier.padding(start = 16.dp, top = 12.dp).semantics { heading() },
                        style = MaterialTheme.typography.labelLarge, color = MarginTheme.colors.secondaryText)
                }
                SwipeRow(row.item.finished, { actions.setFinished(listOf(row.id), !row.item.finished) }, ::remove, "Remove") {
                    ItemRow(row, base.copy(place = index + 1), { navigator.openItem(row.id) }, { actions.togglePlay(row.id) }, rowMenu)
                }
                HorizontalDivider(color = MarginTheme.colors.border)
            }
        }
    }
    if (renaming) NameDialog("Rename collection", collection.name, "Rename",
        { actions.saveCollection(collection.id, it, collection.itemIds) }) { renaming = false }
    if (assigning) AssignmentDialog(group, { actions.setAssignment(collection.id, it) }) { assigning = false }
    if (deleting) Confirm("Delete “${collection.name}”?", "The items stay in your Library.", "Delete collection", {
        back()
        actions.run { services.library.deleteCollection(collection.id) }
    }) { deleting = false }
}
