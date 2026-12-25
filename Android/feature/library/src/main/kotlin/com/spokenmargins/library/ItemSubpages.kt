package com.spokenmargins.library

import android.content.Intent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** A player that can't do it leaves the page as it is; thrown here it would stop the app. */
private fun CoroutineScope.quietly(block: suspend () -> Unit) = launch {
    try {
        block()
    } catch (cancel: CancellationException) {
        throw cancel
    } catch (failure: Exception) {
        android.util.Log.w("Library", "Couldn't play from here", failure)
    }
}

/** Finds a phrase in the item's stored text; a result moves playback there. */
@Composable
internal fun FindPage(services: Services, item: LibraryItem, text: String, chapters: List<Chapter>, back: () -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    // Off the main thread, so a long book never stalls typing.
    val result by produceState(FindResult(), query, text, chapters) {
        value = withContext(Dispatchers.Default) { findInText(query, text, chapters) }
    }
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxSize()) {
        Bar("Find in text", back)
        OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            label = { Text("Find in text") }, singleLine = true)
        if (query.isNotBlank() && result.matches.isEmpty()) Text("No matches in this text", Modifier.padding(16.dp), color = MarginTheme.colors.secondaryText)
        LazyColumn {
            items(result.matches, key = { it.start }) { match ->
                Column(
                    Modifier.fillMaxWidth().clickable(onClickLabel = "Play from here") {
                        scope.quietly {
                            // A loaded item moves where it is, so a paused one stays paused.
                            if (services.player.state.value.itemId == item.id) services.player.seekToChar(match.start)
                            else services.player.play(item.id, MarginPlace(charStart = match.start))
                            back()
                        }
                    }.heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 10.dp),
                ) {
                    match.chapter?.let { Text(it, style = MaterialTheme.typography.labelMedium, color = MarginTheme.colors.secondaryText) }
                    Text(buildAnnotatedString {
                        append(match.excerpt.substring(0, match.boldStart))
                        withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(match.excerpt.substring(match.boldStart, match.boldEnd)) }
                        append(match.excerpt.substring(match.boldEnd))
                    })
                }
                HorizontalDivider(color = MarginTheme.colors.border)
            }
            if (result.hasMore) item { Text("Showing the first $MAX_MATCHES", Modifier.padding(16.dp), color = MarginTheme.colors.secondaryText) }
        }
    }
}

/** Every Margin on the item, read in the order the source reaches them. */
@Composable
internal fun NotebookPage(
    services: Services,
    navigator: Navigator,
    item: LibraryItem,
    margins: List<Margin>,
    chapters: List<Chapter>,
    text: ItemText?,
    back: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val sections = notebook(item, margins, chapters, text)
    Column(Modifier.fillMaxSize()) {
        Bar("All Margins", back) {
            IconButton(onClick = {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                    .putExtra(Intent.EXTRA_SUBJECT, item.title).putExtra(Intent.EXTRA_TEXT, notebookText(item, sections))
                context.startActivity(Intent.createChooser(send, "Share as text").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }) { Icon(Icons.Outlined.Share, "Share as text") }
        }
        LazyColumn {
            item { Text(item.title, Modifier.padding(16.dp).semantics { heading() }, style = MaterialTheme.typography.headlineSmall) }
            for ((index, section) in sections.withIndex()) {
                section.title?.let { title ->
                    item(key = "section:$index") {
                        Text(title, Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 4.dp).semantics { heading() },
                            style = MaterialTheme.typography.titleMedium)
                    }
                }
                val entries = section.threads.flatMap { listOf(it.root to false) + it.replies.map { reply -> reply to true } }
                items(entries, key = { it.first.id }) { (margin, reply) ->
                    MarginRow(margin, reply, open = { navigator.openMargin(margin.id) }) { scope.quietly { services.player.playMargin(margin.id) } }
                    HorizontalDivider(color = MarginTheme.colors.border)
                }
            }
        }
    }
}
