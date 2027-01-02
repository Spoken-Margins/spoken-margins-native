package com.spokenmargins.nowplaying

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Bookmark
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.FormatQuote
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.Notes
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material.icons.outlined.PlayCircle
import androidx.compose.material.icons.outlined.SmartDisplay
import androidx.compose.material.icons.outlined.TableChart
import androidx.compose.material.icons.outlined.Group
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SmallExtendedFloatingActionButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.SourceElement
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock

/** What a Timeline row can ask for. */
interface TimelineActions {
    fun jump(at: Long)

    /** Plays from [at], paused or not. */
    fun hear(at: Long)
    fun playMargin(margin: Margin)
    fun openMargin(margin: Margin)
    fun share(margin: Margin)
    fun star(margin: Margin)
    fun answer(margin: Margin)
}

/**
 * The rail: chapters and scenes, the source's pictures, tables and links, and every Margin where it was made. It follows
 * playback until the listener scrolls; the button that resumes following floats, so no row moves when it appears.
 */
@Composable
fun TimelinePane(
    rows: List<TimelineRow>,
    kind: ItemKind,
    textLength: Int,
    position: Long,
    folding: ChapterFolding,
    onFolding: (ChapterFolding) -> Unit,
    actions: TimelineActions,
    modifier: Modifier = Modifier,
) {
    val current = currentRowId(rows, position)
    val visible = folding.visible(rows)
    val list = rememberLazyListState()
    val dragged by list.interactionSource.collectIsDraggedAsState()
    var follows by remember { mutableStateOf(true) }
    var table by remember { mutableStateOf<SourceElement?>(null) }
    val members = ChapterFolding.members(rows)

    LaunchedEffect(dragged) { if (dragged) follows = false }
    LaunchedEffect(rows, current) { onFolding(folding.sync(rows, current)) }
    LaunchedEffect(current, follows, visible.size) {
        val index = visible.indexOfFirst { it.id == current }
        if (follows && index >= 0) list.animateScrollToItem((index - 1).coerceAtLeast(0))
    }

    Box(modifier.fillMaxSize()) {
        LazyColumn(state = list, contentPadding = PaddingValues(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 72.dp)) {
            if (visible.isEmpty()) item {
                Text("This session is just beginning. Source positions, Margins and reflections will appear here in listening order.",
                    color = MarginTheme.colors.secondaryText, modifier = Modifier.padding(16.dp))
            }
            items(visible, key = { it.id }) { row ->
                val hidden = if (row.id in folding.folded) members[row.id].orEmpty() else emptyList()
                Row(Modifier.height(IntrinsicSize.Min), verticalAlignment = Alignment.Top) {
                    Spine(row, row.id == current)
                    Box(Modifier.weight(1f).padding(vertical = 4.dp)) {
                        RailRow(row, kind, textLength, row.id == current, hidden, actions, openTable = { table = it })
                    }
                    if (row.id in members) FoldButton(
                        title = (row as TimelineRow.ChapterRow).chapter.title,
                        hidden = hidden,
                    ) {
                        follows = false
                        onFolding(folding.toggle(row.id, rows))
                    }
                }
            }
        }
        if (!follows) SmallExtendedFloatingActionButton(
            onClick = { follows = true },
            icon = { Icon(Icons.Outlined.MyLocation, contentDescription = null) },
            text = { Text("Follow playback") },
            modifier = Modifier.align(Alignment.BottomCenter).padding(12.dp),
        )
    }
    table?.let { TableDialog(it) { table = null } }
}

/** The rail itself. A Margin's mark is a ring, a chapter's a filled dot, so the two read apart without colour. */
@Composable
private fun Spine(row: TimelineRow, current: Boolean) {
    val colors = MarginTheme.colors
    Box(Modifier.width(24.dp).fillMaxHeight()) {
        Box(Modifier.width(2.dp).fillMaxHeight().align(Alignment.Center).background(colors.border))
        val mark = Modifier.align(Alignment.TopCenter).padding(top = 20.dp).size(if (current) 16.dp else 10.dp)
        if (row is TimelineRow.Note) Box(mark.background(MaterialTheme.colorScheme.background, CircleShape).border(3.dp, colors.ochre, CircleShape))
        else Box(mark.background(colors.evergreen, CircleShape))
    }
}

@Composable
private fun FoldButton(title: String, hidden: List<TimelineRow>, onClick: () -> Unit) {
    val folded = hidden.isNotEmpty()
    // Not an IconButton: that clips to a 40 dp circle, too small for the count and the chevron at large text.
    Box(
        Modifier.padding(top = 4.dp).minimumInteractiveComponentSize().sizeIn(minWidth = 40.dp, minHeight = 40.dp)
            .clickable(interactionSource = null, indication = ripple(bounded = false, radius = 20.dp), role = Role.Button, onClick = onClick)
            .semantics {
                contentDescription = if (folded) "Show $title" else "Fold $title"
                if (folded) stateDescription = hiddenText(hidden)
            },
        contentAlignment = Alignment.Center,
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (folded) Text("${hidden.size}", style = MaterialTheme.typography.labelLarge)
            Icon(if (folded) Icons.Outlined.ChevronRight else Icons.Outlined.ExpandMore, contentDescription = null)
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun RailCard(current: Boolean, onClick: () -> Unit, indent: Int = 0, menu: @Composable (close: () -> Unit) -> Unit = {},
                     hasMenu: Boolean = false, content: @Composable () -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Card(
            colors = CardDefaults.cardColors(
                containerColor = if (current) MarginTheme.colors.softGreen else MarginTheme.colors.panel,
                contentColor = MarginTheme.colors.text,
            ),
            modifier = Modifier.fillMaxWidth().padding(start = (indent * 20).dp),
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .combinedClickable(onClick = onClick, onLongClick = if (hasMenu) ({ open = true }) else null,
                        onLongClickLabel = if (hasMenu) "Margin actions" else null)
                    .heightIn(min = 48.dp).padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) { content() }
        }
        if (hasMenu) DropdownMenu(open, { open = false }) { menu { open = false } }
    }
}

@Composable
private fun KindLine(icon: ImageVector?, words: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        icon?.let { Icon(it, contentDescription = null, Modifier.size(16.dp), tint = MarginTheme.colors.secondaryText) }
        Text(words, style = MaterialTheme.typography.labelMedium, color = MarginTheme.colors.secondaryText)
    }
}

private fun placeWords(at: Long, kind: ItemKind, textLength: Int): String = when {
    at == Long.MAX_VALUE -> "No place"
    kind == ItemKind.Audio -> clock(at)
    textLength > 0 -> "${(at * 100 / textLength).coerceIn(0, 100)}%"
    else -> ""
}

@Composable
private fun RailRow(row: TimelineRow, kind: ItemKind, textLength: Int, current: Boolean, hidden: List<TimelineRow>,
                    actions: TimelineActions, openTable: (SourceElement) -> Unit) {
    val place = placeWords(row.at, kind, textLength)
    val here = if (current) "You're here · " else ""
    when (row) {
        is TimelineRow.Beginning -> RailCard(current, { actions.jump(0) }) {
            KindLine(null, "${here}Beginning")
            row.overview?.let { Text(it, maxLines = 3, overflow = TextOverflow.Ellipsis) }
        }
        is TimelineRow.ChapterRow -> RailCard(current, { actions.jump(row.at) }) {
            KindLine(null, here + (if (row.chapter.scene) "Scene" else "Chapter") + " · $place")
            Text(row.chapter.title, style = MaterialTheme.typography.titleMedium)
            row.chapter.summary?.let { Text(it, maxLines = 3, overflow = TextOverflow.Ellipsis, color = MarginTheme.colors.secondaryText) }
            if (hidden.isNotEmpty()) Text(hiddenText(hidden), style = MaterialTheme.typography.labelMedium)
        }
        is TimelineRow.Element ->
            if (row.element.kind == "cited_footnote") FootnoteRow(row.element, current, "$here$place") { actions.hear(row.at) }
            else ElementRow(row.element, current, "$here$place", { actions.jump(row.at) }, openTable)
        is TimelineRow.Note -> NoteRow(row, current, place, actions)
    }
}

@Composable
private fun ElementRow(element: SourceElement, current: Boolean, place: String, jump: () -> Unit, openTable: (SourceElement) -> Unit) {
    val uri = LocalUriHandler.current
    val open = {
        when {
            element.kind == "table" && element.rows != null -> openTable(element)
            element.url != null && element.kind != "picture" -> runCatching { uri.openUri(element.url!!) }.let {}
            else -> jump()
        }
    }
    val (icon, name) = when (element.kind) {
        "picture" -> Icons.Outlined.Image to "Picture"
        "embed" -> Icons.Outlined.SmartDisplay to "Video or embed"
        "table" -> Icons.Outlined.TableChart to "Table"
        "caption" -> Icons.Outlined.Image to "Caption"
        "footnote" -> Icons.Outlined.Notes to "Footnote"
        "reference" -> Icons.Outlined.Notes to "Reference"
        "figure_text", "figureText" -> Icons.Outlined.Image to "Figure text"
        else -> Icons.Outlined.Link to ("Link" + (element.host?.let { " · $it" } ?: ""))
    }
    RailCard(current, open) {
        KindLine(icon, "$name · $place")
        if (element.kind == "picture") Picture(
            element.url, element.altText ?: element.label,
            Modifier.fillMaxWidth().heightIn(max = 220.dp), ContentScale.Fit,
        )
        Text(element.label, maxLines = 4, overflow = TextOverflow.Ellipsis)
    }
}

/** A footnote at the sentence that cites it: a tap plays that sentence. The note's first words are shown. */
@Composable
private fun FootnoteRow(element: SourceElement, current: Boolean, place: String, hear: () -> Unit) {
    RailCard(current, hear) {
        KindLine(Icons.Outlined.Notes, "${element.label} · $place")
        element.altText?.let { Text(it, maxLines = 4, overflow = TextOverflow.Ellipsis) }
        Text("Play the sentence", style = MaterialTheme.typography.labelMedium, color = MarginTheme.colors.secondaryText)
    }
}

@Composable
private fun NoteRow(row: TimelineRow.Note, current: Boolean, place: String, actions: TimelineActions) {
    val margin = row.margin
    val friend = margin.senderName
    val who = when {
        friend != null -> "From $friend"
        row.depth > 0 -> "Your reply"
        else -> "Your Margin"
    }
    RailCard(
        current,
        onClick = { if (margin.audioPath != null) actions.playMargin(margin) else actions.openMargin(margin) },
        indent = row.depth,
        hasMenu = true,
        menu = { close ->
            MenuLine("Open") { close(); actions.openMargin(margin) }
            if (row.at != Long.MAX_VALUE) MenuLine("Play source from here") { close(); actions.jump(row.at) }
            MenuLine("Answer") { close(); actions.answer(margin) }
            MenuLine(if (margin.starred) "Remove star" else "Star") { close(); actions.star(margin) }
            if (friend == null) MenuLine("Share") { close(); actions.share(margin) }
        },
    ) {
        val icon = when {
            margin.starred -> Icons.Outlined.Bookmark
            friend != null -> Icons.Outlined.Group
            margin.audioPath != null -> Icons.Outlined.PlayCircle
            else -> Icons.Outlined.FormatQuote
        }
        val length = margin.audioDurationMs?.let { " · ${clock(it)}" }.orEmpty()
        KindLine(icon, "$who · $place$length" + (if (!margin.heard) " · New" else "") + (if (margin.starred) " · Starred" else ""))
        Text(
            margin.text ?: if (margin.transcribing) "Writing down the words…" else "Voice Margin",
            maxLines = 6, overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun MenuLine(words: String, onClick: () -> Unit) = DropdownMenuItem(text = { Text(words) }, onClick = onClick)

@Composable
private fun TableDialog(element: SourceElement, close: () -> Unit) {
    AlertDialog(
        onDismissRequest = close,
        confirmButton = { TextButton(close) { Text("Done") } },
        title = { Text("Table") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()).horizontalScroll(rememberScrollState())) {
                element.rows.orEmpty().forEachIndexed { index, cells ->
                    Row(Modifier.semantics(mergeDescendants = true) {}) {
                        cells.forEach {
                            Text(it, Modifier.width(140.dp).padding(6.dp),
                                style = if (index == 0) MaterialTheme.typography.titleSmall else MaterialTheme.typography.bodyMedium)
                        }
                    }
                }
            }
        },
    )
}
