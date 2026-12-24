package com.spokenmargins.library

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.FormatQuote
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Replay
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxDefaults
import androidx.compose.material3.SwipeToDismissBoxState
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.DownloadState
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.launch

/** What a row shows besides the item itself. */
internal data class RowContext(
    val playingId: String? = null,
    val loadedId: String? = null,
    val speed: Float = 1f,
    val matched: String? = null,
    val collectionNames: List<String> = emptyList(),
    /** "3" before the detail line on a collection's page. */
    val place: Int? = null,
)

/** The long-press menu, the ⋮ button and the TalkBack actions of a row, from one list. */
internal fun rowActions(row: LibraryRow, queued: Boolean, actions: Actions, addToCollection: () -> Unit): List<MenuAction> = buildList {
    val id = row.id
    if (row.item.finished) add(MenuAction("Mark unfinished") { actions.setFinished(listOf(id), false) })
    else add(MenuAction("Mark finished") { actions.setFinished(listOf(id), true) })
    if (row.item.kind == com.spokenmargins.contracts.ItemKind.Audio) {
        if (row.item.downloadState == DownloadState.Downloading || row.item.downloadState == DownloadState.WaitingForWiFi)
            add(MenuAction("Cancel download") { actions.removeDownload(id) })
        else if (row.item.downloaded) add(MenuAction("Remove download") { actions.removeDownload(id) })
        else add(MenuAction("Download") { actions.download(id) })
    }
    add(MenuAction("Play next") { actions.playNext(id) })
    if (queued) add(MenuAction("Remove from queue") { actions.queueRemove(listOf(id)) })
    else add(MenuAction("Add to queue") { actions.queueAppend(listOf(id)) })
    add(MenuAction("Add to collection…", run = addToCollection))
    add(MenuAction("Move to Recently Deleted", destructive = true) { actions.trash(listOf(id)) })
}

/** Swiping right marks finished or unfinished; swiping left deletes (with Undo). The row springs back either way. */
@Composable
internal fun SwipeRow(finished: Boolean, toggleFinished: () -> Unit, delete: () -> Unit, deleteLabel: String = "Delete", content: @Composable () -> Unit) {
    // Not the saveable state: a list keeps that by key, so a row brought back with Undo would return already swiped
    // and delete itself again.
    val threshold = SwipeToDismissBoxDefaults.positionalThreshold
    val state = remember { SwipeToDismissBoxState(SwipeToDismissBoxValue.Settled, threshold) }
    val scope = rememberCoroutineScope()
    // One swipe, one action: the box can report the same dismissal again when the row redraws before it has sprung
    // back, which would mark an item finished and then unfinished.
    var handled by remember { mutableStateOf(false) }
    SwipeToDismissBox(
        state = state,
        onDismiss = { value ->
            if (!handled && value != SwipeToDismissBoxValue.Settled) {
                handled = true
                if (value == SwipeToDismissBoxValue.StartToEnd) toggleFinished() else delete()
                scope.launch {
                    state.reset()
                    handled = false
                }
            }
        },
        backgroundContent = {
            val start = state.dismissDirection == SwipeToDismissBoxValue.StartToEnd
            val danger = state.dismissDirection == SwipeToDismissBoxValue.EndToStart
            if (start || danger) Row(
                Modifier.fillMaxSize().background(if (danger) MarginTheme.colors.dangerBackground else MarginTheme.colors.softGreen)
                    .padding(horizontal = 24.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = if (start) Arrangement.Start else Arrangement.End,
            ) {
                val tint = if (danger) MarginTheme.colors.dangerText else MarginTheme.colors.evergreen
                Icon(if (danger) Icons.Outlined.Delete else if (finished) Icons.Outlined.Replay else Icons.Outlined.CheckCircle, null, tint = tint)
                Text(
                    if (danger) deleteLabel else if (finished) "Unfinished" else "Finished",
                    Modifier.padding(start = 8.dp), color = tint,
                )
            }
        },
    ) { Box(Modifier.background(MaterialTheme.colorScheme.surface)) { content() } }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun ItemRow(
    row: LibraryRow,
    context: RowContext,
    open: () -> Unit,
    play: () -> Unit,
    menu: List<MenuAction>,
    selected: Boolean? = null,
    toggleSelected: () -> Unit = {},
    startSelecting: (() -> Unit)? = null,
) {
    var menuOpen by remember { mutableStateOf(false) }
    val item = row.item
    val playing = context.playingId == item.id
    val large = LocalDensity.current.fontScale >= 1.5f
    val detail = listOfNotNull(context.place?.toString(), detailLine(row, context.speed, context.matched, context.collectionNames)).joinToString(" · ")
    val spoken = listOfNotNull(
        context.place?.let { "Number $it" }, item.title, progressWords(row, context.speed).spoken, byline(item), kindLabel(item),
        downloadWords(item), context.matched, marginsSpoken(row),
    ).joinToString(". ")
    val selecting = selected != null

    val artwork: @Composable () -> Unit = {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.semantics(mergeDescendants = true) {}) {
            Artwork(item, 48.dp)
            val total = row.marginTotal
            if (total > 0) Row(Modifier.padding(top = 4.dp).semantics { contentDescription = "" }, verticalAlignment = Alignment.CenterVertically) {
                // A filled dot marks a friend's unheard Margins; the spoken label says it in words.
                if (row.shared.new > 0) Box(Modifier.padding(end = 3.dp).size(8.dp).background(MarginTheme.colors.plum, CircleShape))
                Icon(Icons.Outlined.FormatQuote, null, Modifier.size(12.dp), tint = MarginTheme.colors.secondaryText)
                Text(if (total > 99) "99+" else "$total", style = MaterialTheme.typography.labelSmall, color = MarginTheme.colors.secondaryText)
            }
        }
    }
    val words: @Composable (Modifier) -> Unit = { modifier ->
        Column(
            modifier.semantics(mergeDescendants = true) {
                contentDescription = spoken
                if (context.loadedId == item.id) stateDescription = "Now playing"
                if (!selecting) customActions = menu.map { action -> CustomAccessibilityAction(action.title) { action.run(); true } }
            },
        ) {
            Text(item.title, style = MaterialTheme.typography.titleMedium, maxLines = if (large) Int.MAX_VALUE else 2, overflow = TextOverflow.Ellipsis)
            Text(detail, style = MaterialTheme.typography.bodyMedium, color = MarginTheme.colors.secondaryText,
                maxLines = if (large) Int.MAX_VALUE else 2, overflow = TextOverflow.Ellipsis)
        }
    }
    val controls: @Composable () -> Unit = {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(contentAlignment = Alignment.Center) {
                if (row.inProgress) CircularProgressIndicator(
                    { row.percent / 100f }, Modifier.size(44.dp), color = MarginTheme.colors.evergreen,
                    trackColor = MarginTheme.colors.border, strokeWidth = 2.5.dp,
                )
                IconButton(onClick = play) {
                    val verb = if (playing) "Pause" else if (item.finished) "Replay" else if (row.inProgress) "Continue" else "Start"
                    Icon(if (playing) Icons.Outlined.Pause else Icons.Outlined.PlayArrow, "$verb ${item.title}", tint = MarginTheme.colors.evergreen)
                }
            }
            Box {
                IconButton(onClick = { menuOpen = true }) { Icon(Icons.Outlined.MoreVert, "More for ${item.title}") }
                ActionMenu(menuOpen, { menuOpen = false }, menu)
            }
        }
    }

    val modifier = Modifier.fillMaxWidth()
        .combinedClickable(
            onClick = { if (selecting) toggleSelected() else open() },
            onLongClick = { if (!selecting && startSelecting != null) startSelecting() else if (!selecting) menuOpen = true },
            onLongClickLabel = if (startSelecting != null) "Select" else "More",
        )
        .padding(start = 16.dp, end = 4.dp, top = 10.dp, bottom = 10.dp)
    val tick: @Composable () -> Unit = { if (selected != null) Checkbox(selected, { toggleSelected() }, Modifier.semantics { contentDescription = "Select ${item.title}" }) }

    // At large text the title gets the whole width; the picture and buttons move to their own line.
    if (large) Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        words(Modifier.fillMaxWidth())
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            tick(); artwork()
            if (!selecting) controls()
        }
    } else Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        tick()
        artwork()
        words(Modifier.weight(1f))
        if (!selecting) controls()
    }
}
