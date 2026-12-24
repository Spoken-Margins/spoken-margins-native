package com.spokenmargins.nowplaying

import androidx.compose.foundation.background
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.material3.TextButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.KeyboardArrowUp
import androidx.compose.material.icons.outlined.Close
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.FormatQuote
import androidx.compose.material.icons.outlined.GraphicEq
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SmallExtendedFloatingActionButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MapChapter
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.TextBlock
import com.spokenmargins.contracts.TranscriptLine
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock

/** A list that keeps [current] in view until the listener scrolls, with a floating way back. */
@Composable
private fun <T> FollowingList(items: List<T>, current: Int, key: (Int, T) -> Any, modifier: Modifier,
                              shown: Int = -1, row: @Composable (index: Int, item: T) -> Unit) {
    val list = rememberLazyListState()
    val dragged by list.interactionSource.collectIsDraggedAsState()
    var follows by remember { mutableStateOf(true) }
    LaunchedEffect(dragged) { if (dragged) follows = false }
    LaunchedEffect(current, follows) {
        if (follows && current >= 0 && shown < 0) list.animateScrollToItem((current - 1).coerceAtLeast(0))
    }
    // A search result takes the view; following resumes only when the listener asks.
    LaunchedEffect(shown) {
        if (shown >= 0) {
            follows = false
            list.animateScrollToItem(shown)
        }
    }
    Box(modifier.fillMaxSize()) {
        LazyColumn(state = list, contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 96.dp)) {
            itemsIndexed(items, key) { index, item -> row(index, item) }
        }
        if (!follows) SmallExtendedFloatingActionButton(
            onClick = { follows = true },
            icon = { Icon(Icons.Outlined.MyLocation, contentDescription = null) },
            text = { Text("Follow playback") },
            modifier = Modifier.align(Alignment.BottomCenter).padding(12.dp),
        )
    }
}

/** The article, paper or book as it is read: the spoken words marked, a tap goes there. Pictures show as captions. */
@Composable
fun ReadingPane(text: ItemText, state: PlayerState, margins: List<Margin>, seek: (Int) -> Unit, openMargin: (Margin) -> Unit,
                modifier: Modifier = Modifier, found: IntRange? = null) {
    // A picture has no words and starts where the passage after it does. It is drawn on the Timeline, which loads it
    // only when the listener opens that, so it has no row here.
    val blocks = text.blocks.filter { it.kind != TextBlock.Kind.Figure }.ifEmpty { listOf(TextBlock(0, text.text.length)) }
    val spoken = state.spokenStart
    val current = if (spoken == null) -1 else blocks.indexOfLast { it.start <= spoken }
    val shown = found?.let { range -> blocks.indexOfLast { it.start <= range.first } } ?: -1
    FollowingList(blocks, current, { index, block -> "$index-${block.start}" }, modifier, shown) { index, block ->
        val here = margins.filter { m -> m.place.charStart?.let { it >= block.start && it < block.end } == true }
        Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.Top) {
            Block(text.text, block, state, here, index == current, seek, Modifier.weight(1f), found)
            here.firstOrNull()?.let { margin ->
                IconButton({ openMargin(margin) }) {
                    Icon(Icons.Outlined.FormatQuote, contentDescription = margin.senderName?.let { "Margin from $it" } ?: "Your Margin",
                        tint = MarginTheme.colors.ochreText)
                }
            }
        }
    }
}

@Composable
private fun Block(all: String, block: TextBlock, state: PlayerState, margins: List<Margin>, current: Boolean,
                  seek: (Int) -> Unit, modifier: Modifier, found: IntRange?) {
    val colors = MarginTheme.colors
    val start = block.start.coerceIn(0, all.length)
    val end = block.end.coerceIn(start, all.length)
    val words = all.substring(start, end)
    val shown: AnnotatedString = buildAnnotatedString {
        append(words)
        fun span(from: Int?, to: Int?, style: SpanStyle) {
            if (from == null || to == null) return
            val a = (from - start).coerceIn(0, words.length)
            val b = (to - start).coerceIn(0, words.length)
            if (b > a) addStyle(style, a, b)
        }
        // Underline marks a Margin's words and a filled band the spoken ones, so neither rests on colour.
        margins.forEach { span(it.place.charStart, it.place.charEnd, SpanStyle(textDecoration = TextDecoration.Underline)) }
        span(state.spokenStart, state.spokenEnd, SpanStyle(background = colors.softGreen, fontWeight = FontWeight.SemiBold))
        // Dark text on the capture yellow reads in light and dark alike.
        span(found?.first, found?.let { it.last + 1 }, SpanStyle(background = colors.captureBackground, color = colors.captureText))
    }
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val type = MaterialTheme.typography
    val style = when (block.kind) {
        TextBlock.Kind.Heading -> if (block.level <= 1) type.headlineSmall else type.titleMedium
        TextBlock.Kind.Code -> type.bodyMedium.copy(fontFamily = FontFamily.Monospace)
        TextBlock.Kind.Footnote -> type.bodyMedium
        TextBlock.Kind.Quote, TextBlock.Kind.Figure -> type.bodyLarge.copy(fontStyle = FontStyle.Italic)
        else -> type.bodyLarge
    }
    Text(
        shown,
        style = style,
        onTextLayout = { layout = it },
        modifier = modifier
            .semantics {
                if (block.kind == TextBlock.Kind.Heading) heading()
                if (current) stateDescription = "Being read"
                onClick("Play from here") { seek(start); true }
            }
            .pointerInput(block, words) {
                detectTapGestures { point ->
                    val offset = layout?.getOffsetForPosition(point) ?: 0
                    seek(start + sentenceStart(words, offset))
                }
            },
    )
}

/** The start of the sentence that holds [offset]. */
fun sentenceStart(words: String, offset: Int): Int {
    var at = offset.coerceIn(0, words.length)
    while (at > 0) {
        if (words[at - 1].isWhitespace()) {
            var before = at - 1
            while (before > 0 && words[before].isWhitespace()) before--
            var end = before
            while (end > 0 && words[end] in "\"”’')]") end--
            if (words[end] in ".!?…" && !words[at].isWhitespace()) return at
        }
        at--
    }
    return 0
}

/** A recording's words, when it has them: the line being said is bold with a bar beside it. */
@Composable
fun TranscriptPane(lines: List<TranscriptLine>, positionMs: Long, seek: (Long) -> Unit, modifier: Modifier = Modifier) {
    val current = lines.indexOfLast { it.startMs <= positionMs }
    FollowingList(lines, current, { index, line -> "$index-${line.startMs}" }, modifier) { index, line ->
        val here = index == current
        Row(
            Modifier.fillMaxWidth().height(IntrinsicSize.Min).clickable(onClickLabel = "Play from here") { seek(line.startMs) }
                .heightIn(min = 48.dp).padding(vertical = 6.dp)
                .semantics { if (here) stateDescription = "Being said" },
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(Modifier.width(4.dp).fillMaxHeight().background(if (here) MarginTheme.colors.evergreen else MaterialTheme.colorScheme.background))
            Column {
                Text(clock(line.startMs), style = MaterialTheme.typography.labelSmall, color = MarginTheme.colors.secondaryText)
                Text(line.text, style = MaterialTheme.typography.bodyLarge, fontWeight = if (here) FontWeight.Bold else FontWeight.Normal)
            }
        }
    }
}

/** A recording with no words: its artwork, its name and the chapter playing. */
@Composable
fun ArtworkPane(state: PlayerState, chapter: MapChapter?, modifier: Modifier = Modifier) {
    Column(
        modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Surface(color = MarginTheme.colors.softGreen, shape = MaterialTheme.shapes.large, modifier = Modifier.size(220.dp)) {
            Picture(state.artworkURL, null, Modifier.fillMaxSize(), ContentScale.Crop) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(Icons.Outlined.GraphicEq, contentDescription = null, Modifier.size(72.dp), tint = MarginTheme.colors.evergreen)
                }
            }
        }
        Text(state.title, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
        chapter?.let {
            Text(it.title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
            it.summary?.let { summary -> Text(summary, color = MarginTheme.colors.secondaryText, textAlign = TextAlign.Center) }
        }
    }
}

/** Find in text: the count, the way to the next match, and playing from it. */
@Composable
fun FindBar(query: String, onQuery: (String) -> Unit, index: Int, count: Int, onIndex: (Int) -> Unit, play: () -> Unit, close: () -> Unit) {
    Surface(color = MarginTheme.colors.panel, contentColor = MarginTheme.colors.text) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(query, onQuery, Modifier.weight(1f), singleLine = true, label = { Text("Find in text") })
                IconButton(close) { Icon(Icons.Outlined.Close, contentDescription = "Close find") }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(if (count == 0) "No matches" else "${index + 1} of $count", Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite })
                IconButton({ onIndex((index - 1 + count) % count) }, enabled = count > 0) {
                    Icon(Icons.Outlined.KeyboardArrowUp, contentDescription = "Previous match")
                }
                IconButton({ onIndex((index + 1) % count) }, enabled = count > 0) {
                    Icon(Icons.Outlined.KeyboardArrowDown, contentDescription = "Next match")
                }
                TextButton(play, enabled = count > 0) { Text("Play from here") }
            }
        }
    }
}
