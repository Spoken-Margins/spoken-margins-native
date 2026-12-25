package com.spokenmargins.margins

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Reply
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.outlined.FormatQuote
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.spokenmargins.design.MarginTheme

internal data class RowAction(val title: String, val run: () -> Unit)

/**
 * One Margin in a list. The body plays its moment, the chevron opens its details (#1866), and a long press offers the
 * same actions TalkBack lists. [caption] says where it was made; no one-line gist is shown (#777).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun MarginRow(
    row: ThreadRow,
    caption: String,
    onTap: () -> Unit,
    onDetails: () -> Unit,
    actions: List<RowAction>,
    maxLines: Int = 2,
) {
    val margin = row.margin
    val colors = MarginTheme.colors
    var menu by remember { mutableStateOf(false) }
    val who = when {
        margin.isFriends -> friendName(margin.senderName)
        row.depth > 0 -> "Your reply"
        else -> null
    }
    val isNew = margin.isFriends && !margin.heard
    val icon = when {
        margin.starred -> Icons.Filled.Star
        margin.replyToId != null -> Icons.AutoMirrored.Outlined.Reply
        margin.isFriends -> Icons.Outlined.Person
        margin.isBareMark -> Icons.Outlined.BookmarkBorder
        !margin.isSpoken -> Icons.Outlined.EditNote
        else -> Icons.Outlined.FormatQuote
    }
    val spoken = listOfNotNull(
        if (margin.isFriends) "Margin from $who" else who ?: "My Margin", if (isNew) "New" else null,
        if (margin.starred) "Starred" else null, caption, row.note, words(margin),
    ).joinToString(". ")
    Column {
        Row(
            Modifier.fillMaxWidth().padding(start = (minOf(row.depth, 3) * 20).dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.weight(1f)) {
                Row(
                    Modifier.fillMaxWidth()
                        .combinedClickable(onClickLabel = "Play or open", onLongClickLabel = "More actions",
                            onClick = onTap, onLongClick = { menu = true })
                        .semantics(mergeDescendants = true) {
                            contentDescription = spoken
                            customActions = actions.map { CustomAccessibilityAction(it.title) { it.run(); true } }
                        }
                        .padding(vertical = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Icon(icon, contentDescription = null, tint = colors.evergreen, modifier = Modifier.size(24.dp))
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (isNew) {
                            Text("● New", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Bold, color = colors.plum)
                        }
                        Text(listOfNotNull(who, caption).joinToString(" · "), style = MaterialTheme.typography.titleSmall)
                        row.note?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText) }
                        val retry = actions.find { it.title == "Retry transcription" }
                        if (retry != null) TextButton(onClick = retry.run, Modifier.touchTarget) { Text("Retry") }
                        Text(words(margin), style = MaterialTheme.typography.bodyLarge, fontFamily = FontFamily.Serif,
                            color = colors.secondaryText, maxLines = maxLines, overflow = TextOverflow.Ellipsis)
                    }
                }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    for (action in actions) DropdownMenuItem(text = { Text(action.title) }, onClick = { menu = false; action.run() })
                }
            }
            IconButton(onClick = onDetails) {
                Icon(Icons.Outlined.ChevronRight, "Details, ${words(margin)}", tint = colors.secondaryText)
            }
        }
        HorizontalDivider(Modifier.background(colors.border))
    }
}
