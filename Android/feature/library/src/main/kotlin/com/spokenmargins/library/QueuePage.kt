package com.spokenmargins.library

import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.QueueMusic
import androidx.compose.material.icons.outlined.DragHandle
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.design.MarginTheme
import kotlin.math.roundToInt

/** The queued items that are still in the Library, in playing order. */
fun queuedRows(queue: List<String>, rows: List<LibraryRow>): List<LibraryRow> {
    val byId = rows.associateBy { it.id }
    return queue.mapNotNull(byId::get)
}

/** [ids] with the entry at [from] put at [to]. */
fun moved(ids: List<String>, from: Int, to: Int): List<String> {
    if (from !in ids.indices) return ids
    val list = ids.toMutableList()
    val id = list.removeAt(from)
    list.add(to.coerceIn(0, list.size), id)
    return list
}

@Composable
internal fun QueueSummary(queued: List<LibraryRow>, open: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClickLabel = "Open the play queue", onClick = open).heightIn(min = 56.dp)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(Icons.AutoMirrored.Outlined.QueueMusic, null, tint = MarginTheme.colors.evergreen)
        Column(Modifier.weight(1f)) {
            Text("Play queue · ${queued.size}", style = MaterialTheme.typography.titleMedium)
            Text("Next: ${queued.first().item.title}", color = MarginTheme.colors.secondaryText, style = MaterialTheme.typography.bodyMedium)
        }
    }
    HorizontalDivider(color = MarginTheme.colors.border)
}

@Composable
internal fun QueuePage(navigator: Navigator, actions: Actions, queued: List<LibraryRow>, base: RowContext, back: () -> Unit) {
    var clearing by remember { mutableStateOf(false) }
    val ids = queued.map { it.id }
    // The row being dragged, and how far the finger has taken it from that row's place.
    var dragging by remember { mutableStateOf<String?>(null) }
    var offset by remember { mutableFloatStateOf(0f) }
    var rowHeight by remember { mutableIntStateOf(0) }
    val latest by rememberUpdatedState(ids)

    fun drop() {
        val id = dragging ?: return
        val from = latest.indexOf(id)
        if (rowHeight > 0 && from >= 0) {
            val to = from + (offset / rowHeight).roundToInt()
            if (to != from) actions.setQueue(moved(latest, from, to))
        }
        dragging = null
        offset = 0f
    }

    Column(Modifier.fillMaxSize()) {
        Bar("Play queue", back) {
            if (queued.isNotEmpty()) TextButton(onClick = { clearing = true }) { Text("Clear") }
        }
        if (queued.isEmpty()) EmptyState(
            "Nothing queued",
            "Choose Play next or Add to queue on an episode, article or PDF, and it plays after the one you are listening to.",
        )
        else LazyColumn(Modifier.fillMaxSize()) {
            item { Text("Plays in this order", Modifier.padding(16.dp), color = MarginTheme.colors.secondaryText) }
            itemsIndexed(queued, key = { _, row -> row.id }) { index, row ->
                val title = row.item.title
                val menu = buildList {
                    if (index > 0) add(MenuAction("Move up") { actions.setQueue(moved(ids, index, index - 1)) })
                    if (index < ids.lastIndex) add(MenuAction("Move down") { actions.setQueue(moved(ids, index, index + 1)) })
                    add(MenuAction("Open") { navigator.openItem(row.id) })
                    add(MenuAction("Remove from queue") { actions.queueRemove(listOf(row.id)) })
                }
                var menuOpen by remember { mutableStateOf(false) }
                val lifted = dragging == row.id
                Surface(
                    shadowElevation = if (lifted) 6.dp else 0.dp,
                    modifier = Modifier.zIndex(if (lifted) 1f else 0f).graphicsLayer { translationY = if (lifted) offset else 0f }
                        .onSizeChanged { rowHeight = it.height },
                ) {
                    SwipeRow(row.item.finished, { actions.setFinished(listOf(row.id), !row.item.finished) },
                        { actions.queueRemove(listOf(row.id)) }, "Remove") {
                        Row(
                            Modifier.fillMaxWidth().clickable(onClickLabel = "Play it now") { actions.playNow(row.id) }
                                .padding(start = 16.dp, end = 4.dp, top = 10.dp, bottom = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Artwork(row.item, 40.dp)
                            Column(Modifier.weight(1f).semantics(mergeDescendants = true) {
                                customActions = menu.map { action -> CustomAccessibilityAction(action.title) { action.run(); true } }
                            }) {
                                Text(title, style = MaterialTheme.typography.titleMedium)
                                Text(detailLine(row, base.speed), color = MarginTheme.colors.secondaryText, style = MaterialTheme.typography.bodyMedium)
                            }
                            Box {
                                IconButton(onClick = { menuOpen = true }) { Icon(Icons.Outlined.MoreVert, "More for $title") }
                                ActionMenu(menuOpen, { menuOpen = false }, menu)
                            }
                            Box(
                                Modifier.size(48.dp).semantics { contentDescription = "Drag to reorder $title" }
                                    .pointerInput(row.id) {
                                        detectDragGestures(
                                            onDragStart = { dragging = row.id; offset = 0f },
                                            onDragEnd = { drop() },
                                            onDragCancel = { dragging = null; offset = 0f },
                                        ) { change, amount -> change.consume(); offset += amount.y }
                                    },
                                contentAlignment = Alignment.Center,
                            ) { Icon(Icons.Outlined.DragHandle, null, tint = MarginTheme.colors.secondaryText) }
                        }
                    }
                }
                HorizontalDivider(color = MarginTheme.colors.border)
            }
            item {
                Text("When what you are listening to ends, the first one here starts.", Modifier.padding(16.dp),
                    color = MarginTheme.colors.secondaryText, style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
    if (clearing) Confirm("Clear the play queue?", "Everything in your Library stays.", "Clear queue", { actions.setQueue(emptyList()) }) { clearing = false }
}
