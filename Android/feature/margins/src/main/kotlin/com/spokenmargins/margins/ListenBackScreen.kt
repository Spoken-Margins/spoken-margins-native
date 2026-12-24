package com.spokenmargins.margins

import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.SkipNext
import androidx.compose.material.icons.outlined.SkipPrevious
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/** "Listen back · Your week": the first row of the Margins tab, once there are 3 Margins on 2 days this week. */
@Composable
internal fun ListenBackCard(plan: ListenBackPlan?, history: ListenBackHistory, margins: List<Margin>, play: (List<String>) -> Unit) {
    val alive = margins.mapTo(mutableSetOf()) { it.id }
    val episode = history.episode.filter { it in alive }
    val paused = history.heardAt == null && history.positionMs > 0 && episode == history.episode
    val heardAt = history.heardAt?.let { runCatching { Instant.parse(it) }.getOrNull() }
    // Once heard, the card stays on "Heard" until there is something not yet sorted to play again.
    val fresh = plan?.takeIf { heardAt == null || it.ids.any { id -> id !in history.sorted } }
    val line: String
    val button: String
    val ids: List<String>
    when {
        paused -> {
            line = "Paused · Margin ${history.position + 1} of ${episode.size}"; button = "Resume"; ids = episode
        }
        fresh != null -> {
            line = if (fresh.margins.size == fresh.weekTotal) countText(fresh.weekTotal) else "${fresh.margins.size} of ${fresh.weekTotal} Margins"
            button = "Play · ${fresh.minutes} min"; ids = fresh.ids
        }
        heardAt != null && episode.isNotEmpty() -> {
            val weekday = DateTimeFormatter.ofPattern("EEEE").format(heardAt.atZone(ZoneId.systemDefault()))
            line = "Heard $weekday · ${countText(episode.size)}"; button = "Play again"; ids = episode
        }
        else -> return
    }
    Card(Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("LISTEN BACK", style = MaterialTheme.typography.labelMedium, color = MarginTheme.colors.ochreText)
            Text("Your week", Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge, color = MarginTheme.colors.text)
            Text(line, color = MarginTheme.colors.secondaryText)
            Button(onClick = { play(ids) }, Modifier.touchTarget) {
                Icon(Icons.Outlined.PlayArrow, contentDescription = null, Modifier.padding(end = 8.dp))
                Text(button)
            }
        }
    }
}

@Composable
internal fun ListenBackScreen(
    services: Services, navigator: Navigator, session: ListenBackSession, margins: List<Margin>, items: List<LibraryItem>,
) {
    val week by session.state.collectAsState()
    val history = week.history
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val byId = margins.associateBy { it.id }
    val margin = byId[session.currentId]
    fun title(m: Margin) = items.find { it.id == m.itemId }?.title ?: m.itemTitle.ifBlank { "Untitled" }
    fun line(m: Margin) = placeLine(m, items.find { it.id == m.itemId }?.textCharacterCount, null, Instant.now())
    BackHandler { session.close() }
    Surface(Modifier.fillMaxSize(), color = MarginTheme.colors.listeningBackground, contentColor = androidx.compose.ui.graphics.Color.White) {
        Column {
            Row(Modifier.fillMaxWidth().padding(8.dp)) {
                TextButton(onClick = session::close, Modifier.touchTarget) {
                    Text("Close", color = MarginTheme.colors.listeningAccent)
                }
            }
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (week.preparing) {
                    Text("Getting it ready…", Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                        style = MaterialTheme.typography.headlineSmall)
                    LinearProgressIndicator(Modifier.fillMaxWidth(), color = MarginTheme.colors.listeningAccent)
                } else if (week.failed) {
                    Text("Your week couldn't be made.", style = MaterialTheme.typography.headlineSmall)
                    Text("Close this and try again. Your Margins are unchanged.")
                } else if (week.ended) {
                    val kept = session.kept(margins)
                    Text("That's your week", Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineMedium)
                    Text("${history.episode.size} heard · " + if (kept.isEmpty()) "none kept" else "${kept.size} kept")
                    for (m in kept) {
                        TextButton(onClick = { session.close(); navigator.openMargin(m.id) }, Modifier.fillMaxWidth().touchTarget) {
                            Column(Modifier.fillMaxWidth()) {
                                Text("${title(m)} · ${line(m)}", color = MarginTheme.colors.listeningAccent)
                                Text(words(m), color = androidx.compose.ui.graphics.Color.White, fontFamily = FontFamily.Serif)
                            }
                        }
                    }
                } else if (margin == null) {
                    Text("That Margin is no longer on this phone.")
                } else {
                    val kept = history.kept.keys.count { it in history.episode }
                    Text("LISTEN BACK · ${history.position + 1} OF ${history.episode.size}" + if (kept > 0) " · $kept KEPT" else "",
                        style = MaterialTheme.typography.labelLarge, color = MarginTheme.colors.listeningAccent)
                    Text(title(margin), Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall)
                    Text(line(margin))
                    Text(words(margin), style = MaterialTheme.typography.titleLarge, fontFamily = FontFamily.Serif)
                    for (reply in margins.filter { it.replyToId == margin.id && it.isFriends }) {
                        Text("${friendName(reply.senderName)} replied: ${words(reply)}")
                    }
                    if (margin.hasPlace) TextButton(onClick = {
                        session.close()
                        scope.launch {
                            momentOf(margin)?.let { attempt { services.player.play(margin.itemId, it) } }
                        }
                        navigator.openNowPlaying()
                    }, Modifier.touchTarget) { Text("Play from here", color = MarginTheme.colors.listeningAccent) }
                    TextButton(onClick = { session.pause(); session.close(); navigator.openCapture(replyToId = margin.id) }, Modifier.touchTarget) {
                        Icon(Icons.Outlined.Mic, null, Modifier.padding(end = 8.dp), tint = MarginTheme.colors.listeningAccent)
                        Text("Add a thought", color = MarginTheme.colors.listeningAccent)
                    }
                }
            }
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (week.ended) {
                    val kept = session.kept(margins)
                    if (kept.isNotEmpty()) Button(onClick = {
                        val note = kept.joinToString("\n") { copyText(it, title(it), items.find { i -> i.id == it.itemId }?.textCharacterCount) }
                        context.startActivity(Intent.createChooser(
                            Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, note), "Make a note"))
                    }, Modifier.fillMaxWidth().touchTarget) { Text("Make a note of ${kept.size} kept") }
                } else if (!week.preparing && !week.failed) {
                    val isKept = margin != null && margin.id in history.kept
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = session::previous, enabled = history.position > 0) {
                            Icon(Icons.Outlined.SkipPrevious, "Previous Margin")
                        }
                        IconButton(onClick = { if (week.playing) session.pause() else session.play() }) {
                            Icon(if (week.playing) Icons.Outlined.Pause else Icons.Outlined.PlayArrow, if (week.playing) "Pause" else "Play")
                        }
                        IconButton(onClick = session::next) { Icon(Icons.Outlined.SkipNext, "Next Margin") }
                    }
                    OutlinedButton(onClick = session::toggleKeep, Modifier.fillMaxWidth().touchTarget) {
                        Icon(if (isKept) Icons.Filled.Bookmark else Icons.Outlined.BookmarkBorder, null,
                            Modifier.padding(end = 8.dp), tint = MarginTheme.colors.listeningAccent)
                        Text(if (isKept) "Kept" else "Keep", color = MarginTheme.colors.listeningAccent)
                    }
                }
            }
        }
    }
}
