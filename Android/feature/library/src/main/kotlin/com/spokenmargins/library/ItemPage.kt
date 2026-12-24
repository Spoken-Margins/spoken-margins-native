package com.spokenmargins.library

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.ListeningSession
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MarginPlace
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.StoreChanges
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.flow.map

private enum class Page { Details, Find, Notebook }

private class Loaded(val item: LibraryItem?)

internal fun dateText(iso: String?): String? = instant(iso)?.let {
    DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withZone(ZoneId.systemDefault()).format(it)
}

private fun start(item: LibraryItem) =
    if (item.kind == ItemKind.Audio) MarginPlace(mediaTimeMs = 0) else MarginPlace(charStart = 0)

@Composable
internal fun ItemPage(services: Services, navigator: Navigator, itemId: String) {
    val loaded by remember(itemId) { services.library.item(itemId).map { Loaded(it) } }.collectAsStateWithLifecycle(null)
    val margins by remember(itemId) { services.margins.forItem(itemId) }.collectAsStateWithLifecycle(emptyList())
    val item = loaded?.item
    // Chapters and text are read once, so read them again when anything writes to the Library.
    val version by StoreChanges.version.collectAsStateWithLifecycle()
    val chapters by produceState(emptyList<Chapter>(), itemId, version) { value = runCatching { services.library.chapters(itemId) }.getOrDefault(emptyList()) }
    val text by produceState<ItemText?>(null, itemId, item?.textCharacterCount, version) { value = runCatching { services.library.text(itemId) }.getOrNull() }
    var page by rememberSaveable { mutableStateOf(Page.Details) }
    LaunchedEffect(item?.kind) { if (item?.kind == ItemKind.Text) services.narration.warmUp() }

    if (item == null) {
        Column(Modifier.fillMaxSize()) {
            Bar("", navigator::back)
            if (loaded != null) EmptyState("Not in your Library", "This item was deleted or moved.", "Back", navigator::back)
        }
        return
    }
    BackHandler(page != Page.Details) { page = Page.Details }
    when (page) {
        Page.Details -> Details(services, navigator, item, margins, chapters, text) { page = it }
        Page.Find -> FindPage(services, item, text?.text.orEmpty(), chapters) { page = Page.Details }
        Page.Notebook -> NotebookPage(services, navigator, item, margins, chapters, text) { page = Page.Details }
    }
}

@Composable
private fun Details(
    services: Services,
    navigator: Navigator,
    item: LibraryItem,
    margins: List<Margin>,
    chapters: List<Chapter>,
    text: ItemText?,
    show: (Page) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val actions = remember(services) { Actions(services, scope, snackbar) }
    val player by services.player.state.collectAsStateWithLifecycle()
    val collections by services.library.collections.collectAsStateWithLifecycle(emptyList())
    var menu by remember { mutableStateOf(false) }
    // Past passes through this item, each with its own place; read again when anything writes to the Library.
    val version by StoreChanges.version.collectAsStateWithLifecycle()
    val sessions by produceState(emptyList<ListeningSession>(), item.id, version) {
        value = runCatching { services.places?.sessions(item.id) }.getOrNull().orEmpty()
    }
    var confirmTrash by remember { mutableStateOf(false) }
    var confirmStartOver by remember { mutableStateOf(false) }
    var nothingToShare by remember { mutableStateOf(false) }
    var adding by rememberSaveable { mutableStateOf(false) }

    val row = rows(listOf(item), margins).single()
    val audio = item.kind == ItemKind.Audio
    val choices = listeningChoices(item, margins)
    val own = margins.filterNot { it.isFriends() }
    val playingThis = player.itemId == item.id && player.playing

    fun share() {
        if (own.isEmpty()) nothingToShare = true else navigator.openShare(item.id, own.map { it.id })
    }
    // From the tap until Now Playing covers this page the button keeps its words and does nothing more. Turning to
    // "Pause" for that moment invites a tap that lands on whatever Now Playing has in the same place.
    var opening by remember(item.id) { mutableStateOf<String?>(null) }
    fun open(words: String?, start: suspend () -> Unit) {
        if (opening != null) return
        opening = words ?: "Starting…"
        actions.run {
            try {
                start()
            } catch (error: Throwable) {
                opening = null
                throw error
            }
            navigator.openNowPlaying()
        }
    }
    fun playFrom(place: MarginPlace?) = open(null) { services.player.play(item.id, place) }
    fun begin(choice: Choice) = open(choice.title) {
        when (val start = choice.start) {
            Start.Play -> services.player.play(item.id)
            Start.FromTheStart -> services.player.play(item.id, start(item))
            is Start.Review -> services.player.reviewMargins(item.id, start.marginIds, start.thenContinue)
            is Start.Without -> services.player.playWithout(item.id, start.marginIds)
        }
    }
    val web = item.sourceURL?.takeIf { webSite(it) != null }
    val large = LocalDensity.current.fontScale >= 1.5f
    val secondChoice: @Composable () -> Unit = {
        choices.secondary?.let { second ->
            OutlinedButton(
                onClick = { begin(second) },
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
            ) { Text(second.title) }
        }
    }

    Scaffold(
        contentWindowInsets = WindowInsets(0),
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            // The listening buttons stay within thumb reach. At large text only the main one is pinned, so there is
            // room to read; the second choice moves under the title.
            Surface(shadowElevation = 4.dp) {
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                    Button(
                        onClick = { if (opening == null && playingThis) services.player.pause() else begin(choices.primary) },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                    ) { Text(opening ?: if (playingThis) "Pause" else choices.primary.title, textAlign = TextAlign.Center) }
                    if (!large) secondChoice()
                }
            }
        },
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            Bar(kindLabel(item), navigator::back) {
                IconButton(onClick = ::share) { Icon(Icons.Outlined.Share, "Share Margins") }
                Box {
                    IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, "${kindLabel(item)} options") }
                    ActionMenu(menu, { menu = false }, buildList {
                        add(MenuAction("Share Margins", run = ::share))
                        add(MenuAction("Export…") { navigator.openExport() })
                        if (!audio) add(MenuAction("Find in text", enabled = !text?.text.isNullOrEmpty()) { show(Page.Find) })
                        add(MenuAction("Read all Margins", enabled = margins.isNotEmpty()) { show(Page.Notebook) })
                        addAll(rowActions(row, item.id in player.queue, actions) { adding = true }.dropLast(1))
                        if (web != null) add(MenuAction("Open original source") { open(context, web) })
                        add(MenuAction("Move to Recently Deleted", destructive = true) { confirmTrash = true })
                    })
                }
            }
            LazyColumn(Modifier.fillMaxSize()) {
                item { Hero(row, chapters.size, margins.size, player.speed) }
                if (large) item { Box(Modifier.padding(horizontal = 16.dp)) { secondChoice() } }
                item {
                    FlowRow(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if ((item.progress ?: 0f) > 0f && !item.finished) OutlinedButton(onClick = { confirmStartOver = true }) { Text("Start over") }
                        if (!audio && !text?.text.isNullOrEmpty()) OutlinedButton(onClick = { show(Page.Find) }) { Text("Find in text") }
                        if (margins.isNotEmpty()) OutlinedButton(onClick = { show(Page.Notebook) }) { Text("Read all Margins") }
                        OutlinedButton(onClick = { actions.setFinished(listOf(item.id), !item.finished) }) {
                            Text(if (item.finished) "Mark not complete" else "Mark complete")
                        }
                    }
                }
                item { Heading("Chapters") }
                if (chapters.isEmpty()) item {
                    Text("No chapters in this source. You can listen from the beginning.",
                        Modifier.padding(horizontal = 16.dp), color = MarginTheme.colors.secondaryText)
                }
                // A publisher's chapter ids can repeat, and a repeated key stops the app.
                itemsIndexed(chapters, key = { index, _ -> "chapter:$index" }) { _, chapter ->
                    ChapterRow(chapter) {
                        playFrom(if (audio) MarginPlace(mediaTimeMs = chapter.startMs) else MarginPlace(charStart = chapter.charStart))
                    }
                    HorizontalDivider(color = MarginTheme.colors.border)
                }
                if (sessions.isNotEmpty()) {
                    item { Heading("Listening sessions") }
                    items(sessions, key = { "session:" + it.id }) { session ->
                        SessionRow(session, audio) {
                            playFrom(if (audio) MarginPlace(mediaTimeMs = session.mediaTimeMs ?: 0) else MarginPlace(charStart = session.charStart))
                        }
                        HorizontalDivider(color = MarginTheme.colors.border)
                    }
                }
                item { Heading("Margins on this ${kindLabel(item).lowercase().let { if (it == "pdf" || it == "epub") it.uppercase() else it }}") }
                if (margins.isEmpty()) item {
                    Text("None yet. Add one while you listen.", Modifier.padding(horizontal = 16.dp), color = MarginTheme.colors.secondaryText)
                }
                items(threads(margins, audio).flatMap { listOf(it.root to false) + it.replies.map { reply -> reply to true } }, key = { "margin:" + it.first.id }) { (margin, reply) ->
                    MarginRow(margin, reply, open = { navigator.openMargin(margin.id) }) {
                        actions.run { services.player.playMargin(margin.id) }
                    }
                    HorizontalDivider(color = MarginTheme.colors.border)
                }
            }
        }
    }

    if (adding) CollectionSheet(listOf(item.id), collections, actions::saveCollection) { adding = false }
    if (confirmTrash) Confirm("Move to Recently Deleted?", "${item.title} can be restored from Recently Deleted.", "Move", {
        actions.run {
            services.library.moveToTrash(listOf(item.id))
            navigator.back()
        }
    }) { confirmTrash = false }
    if (confirmStartOver) Confirm("Start over?", "Playback goes back to the beginning. Your Margins stay where they are.", "Start over", {
        playFrom(start(item))
    }) { confirmStartOver = false }
    if (nothingToShare) AlertDialog(
        onDismissRequest = { nothingToShare = false },
        title = { Text("Nothing to share yet") },
        text = { Text("Add a Margin of your own here first, then share it.") },
        confirmButton = { TextButton(onClick = { nothingToShare = false }) { Text("OK") } },
    )
}

private fun open(context: Context, url: String) {
    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
}

@Composable
private fun Hero(row: LibraryRow, chapterCount: Int, marginCount: Int, speed: Float) {
    val item = row.item
    Column(Modifier.fillMaxWidth().padding(16.dp).semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (item.artworkURL != null) Artwork(item, 112.dp)
        Text(item.title, style = MaterialTheme.typography.headlineMedium, modifier = Modifier.semantics { heading() })
        val secondary = MarginTheme.colors.secondaryText
        byline(item)?.let { Text(it, color = secondary) }
        dateText(item.publishedAt)?.let { Text("Published $it", color = secondary) }
        dateText(item.createdAt)?.let { Text("Added $it", color = secondary) }
        val facts = listOfNotNull(
            lengthSeconds(item, speed)?.let(::shortTime),
            if (chapterCount == 1) "1 chapter" else if (chapterCount > 1) "$chapterCount chapters" else null,
            if (marginCount == 1) "1 Margin" else if (marginCount > 1) "$marginCount Margins" else null,
            downloadWords(item),
            if (item.finished) "Completed" else if (row.inProgress) "${row.percent}% listened" else null,
        )
        Text(facts.joinToString(" · "), fontWeight = FontWeight.SemiBold)
        item.downloadError?.let { Text(it, color = MarginTheme.colors.dangerText) }
        item.description?.takeIf { it.isNotBlank() }?.let { Text(it.trim(), maxLines = 6, overflow = TextOverflow.Ellipsis) }
        val unheard = row.shared.new
        if (unheard > 0) {
            val who = row.shared.senders.singleOrNull() ?: "Your friends"
            Text("$who left ${if (unheard == 1) "a new Margin" else "$unheard new Margins"} here.", color = MarginTheme.colors.plum)
        }
    }
}

@Composable
private fun Heading(title: String) {
    Text(title, Modifier.padding(start = 16.dp, end = 16.dp, top = 24.dp, bottom = 8.dp).semantics { heading() },
        style = MaterialTheme.typography.titleLarge)
}

@Composable
private fun SessionRow(session: ListeningSession, audio: Boolean, play: () -> Unit) {
    val title = dateText(session.updatedAt ?: session.createdAt)?.let { "Listened $it" } ?: "Earlier session"
    val detail = listOfNotNull(
        if (session.finished) "Finished" else "${session.percent}%",
        session.mediaTimeMs?.takeIf { audio }?.let { "at ${clock(it)}" },
        if (session.marginCount == 1) "1 Margin" else "${session.marginCount} Margins",
    ).joinToString(" · ")
    Row(Modifier.fillMaxWidth().heightIn(min = 58.dp).padding(start = 16.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            Text(detail, color = MarginTheme.colors.secondaryText, style = MaterialTheme.typography.bodyMedium)
        }
        // A text session with no saved place has nowhere to go back to.
        if (audio || session.charStart != null) IconButton(onClick = play) {
            Icon(Icons.Outlined.PlayArrow, "Resume this session, $title", tint = MarginTheme.colors.evergreen)
        }
    }
}

@Composable
private fun ChapterRow(chapter: Chapter, play: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClickLabel = "Play from this chapter", onClick = play)
            .heightIn(min = 52.dp).padding(horizontal = 16.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        chapter.startMs?.let { Text(clock(it), color = MarginTheme.colors.evergreen, style = MaterialTheme.typography.labelMedium) }
        Column(Modifier.weight(1f)) {
            Text(chapter.title, style = MaterialTheme.typography.titleMedium)
            chapter.summary?.let { Text(it, color = MarginTheme.colors.secondaryText, style = MaterialTheme.typography.bodyMedium) }
        }
        Icon(Icons.Outlined.PlayArrow, null, tint = MarginTheme.colors.evergreen)
    }
}

@Composable
internal fun MarginRow(margin: Margin, reply: Boolean, open: () -> Unit, play: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClickLabel = "Open Margin", onClick = open)
            .padding(start = if (reply) 40.dp else 16.dp, end = 4.dp, top = 10.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).semantics(mergeDescendants = true) {}) {
            margin.place.quote?.let { Text("“${it.trim()}”", color = MarginTheme.colors.secondaryText, style = MaterialTheme.typography.bodyMedium) }
            Text(words(margin))
            val meta = listOfNotNull(
                placeLabel(margin), if (margin.isFriends()) margin.senderName ?: "A friend" else "You",
                if (reply) "Reply" else null, if (margin.isFriends() && !margin.heard) "New" else null, if (margin.starred) "Starred" else null,
            ).joinToString(" · ")
            Text(meta, style = MaterialTheme.typography.labelMedium, color = MarginTheme.colors.secondaryText)
        }
        IconButton(onClick = play, modifier = Modifier.semantics { contentDescription = "Play Margin: ${words(margin)}" }) {
            Icon(Icons.Outlined.PlayArrow, null, tint = MarginTheme.colors.evergreen)
        }
    }
}
