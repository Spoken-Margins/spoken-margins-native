package com.spokenmargins.margins

import androidx.activity.compose.BackHandler
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.material.icons.outlined.Description
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Clear
import androidx.compose.material.icons.outlined.IosShare
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.UnfoldMore
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.flow.first
import java.io.File
import java.time.Instant

internal class MarginsViewModel(services: Services, store: ListenBackStore, folder: File) : ViewModel() {
    private val renderer = ListenBackRenderer(services.narration, MediaCodecDecoder(), services.player::localAudio)
    val listenBack = ListenBackSession(services.player, store, viewModelScope, { ids ->
        val all = services.margins.all.first()
        val margins = ids.mapNotNull { id -> all.find { it.id == id } }
        val script = listenBackScript(ListenBackPlan(margins, margins.size, 0), services.library.items.first(), all)
        renderer.render(script, File(folder, "week-${System.currentTimeMillis()}.wav"))
    })
}

/** The Margins tab: the listener's Margins grouped by item, the ones friends shared, and the week's Listen Back. */
@Composable
fun MarginsScreen(services: Services, navigator: Navigator) {
    val context = LocalContext.current.applicationContext
    val model = viewModel(key = "margins") { MarginsViewModel(services, PreferencesListenBackStore(context), File(context.filesDir, "listen_back")) }
    MarginsContent(services, navigator, model.listenBack)
}

@Composable
internal fun MarginsContent(services: Services, navigator: Navigator, listenBack: ListenBackSession, now: Instant = Instant.now()) {
    val margins by services.margins.all.collectAsState(emptyList())
    val items by services.library.items.collectAsState(emptyList())
    val collections by services.library.collections.collectAsState(emptyList())
    val week by listenBack.state.collectAsState()
    var query by rememberSaveable { mutableStateOf("") }
    var filterName by rememberSaveable { mutableStateOf(MarginFilter.Mine.name) }
    var scopeKey by rememberSaveable { mutableStateOf("") }
    var reading by rememberSaveable { mutableStateOf<String?>(null) }
    val filter = MarginFilter.valueOf(filterName)
    val scope = scopeFrom(scopeKey)
    val actions = rememberActions()
    val context = LocalContext.current
    val exporter = rememberExporter(services)
    val chapters = remember { mutableStateMapOf<String, List<Chapter>>() }
    val shown = remember(margins, items, collections, filter, scope, query) {
        groups(margins, items, collections, filter, scope, query)
    }
    val itemIds = margins.map { it.itemId }.distinct()
    LaunchedEffect(itemIds) {
        for (id in itemIds) if (id !in chapters) chapters[id] = runCatching { services.library.chapters(id) }.getOrDefault(emptyList())
    }
    val lengths = items.associate { it.id to it.textCharacterCount }

    fun play(margin: Margin) {
        val moment = momentOf(margin) ?: return navigator.openMargin(margin.id)
        // Not marked heard here: the source starts ahead of the Margin, and the listener may never reach it.
        actions.run { services.player.play(margin.itemId, moment) }
    }
    fun rowActions(margin: Margin): List<RowAction> = buildList {
        if (margin.hasPlace) {
            add(RowAction(if (!margin.isSpoken && !margin.isFriends) "Go to this place" else "Play this moment") { play(margin) })
        }
        if (margin.transcriptFailed && !margin.isFriends) {
            add(RowAction("Retry transcription") { actions.run { services.margins.retryTranscription(margin.id) } })
        }
        add(RowAction("Details") { navigator.openMargin(margin.id) })
        add(RowAction("Copy with context") {
            copyToClipboard(context, copyText(margin, items.find { it.id == margin.itemId }?.title ?: margin.itemTitle, lengths[margin.itemId]))
        })
        if (!margin.isFriends) {
            add(RowAction(if (margin.starred) "Unstar" else "Star") { actions.run { services.margins.setStarred(margin.id, !margin.starred) } })
        }
    }
    val row: @Composable (ThreadRow, Int) -> Unit = { thread, lines ->
        val margin = thread.margin
        MarginRow(thread, placeLine(margin, lengths[margin.itemId], chapterAt(chapters[margin.itemId], margin), now),
            onTap = { play(margin) }, onDetails = { navigator.openMargin(margin.id) }, actions = rowActions(margin), maxLines = lines)
    }

    if (week.open) {
        ListenBackScreen(services, navigator, listenBack, margins, items)
        return
    }
    val readingId = reading
    if (readingId != null) {
        BackHandler { reading = null }
        ReadingView(items.find { it.id == readingId }?.title ?: "Margins", threads(margins.filter { it.itemId == readingId }),
            onBack = { reading = null }) { row(it, Int.MAX_VALUE) }
        return
    }

    Column(Modifier.fillMaxSize()) {
        ScreenBar("Margins") {
            if (margins.any { !it.isFriends }) {
                IconButton(onClick = navigator::openExport) { Icon(Icons.Outlined.IosShare, "Export Margins") }
            }
        }
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
            LazyColumn(Modifier.widthIn(max = 720.dp).fillMaxSize().padding(horizontal = 16.dp)) {
                // Searching hides the week; it ignores scope and filter.
                if (query.isEmpty()) item("week") {
                    val history = week.history
                    val plan = remember(margins, history.sorted, history.heardAt) {
                        ListenBackPlanner.plan(margins, heard = if (history.heardAt != null) history.episode.toSet() else emptySet(),
                            sorted = history.sorted, now = now)
                    }
                    ListenBackCard(plan, history, margins) { ids ->
                        listenBack.open(ids, episodeStamp(ids.mapNotNull { id -> margins.find { it.id == id } }))
                    }
                }
                item("search") {
                    OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth().padding(vertical = 8.dp), singleLine = true,
                        label = { Text("Search your notes or a title") },
                        leadingIcon = { Icon(Icons.Outlined.Search, null) },
                        trailingIcon = {
                            if (query.isNotEmpty()) IconButton(onClick = { query = "" }) { Icon(Icons.Outlined.Clear, "Clear search") }
                        })
                }
                item("scope") {
                    ScopeRow(scope, items.filter { item -> margins.any { it.itemId == item.id } }, collections,
                        countText(shown.sumOf { it.count })) { scopeKey = keyOf(it) }
                }
                item("filters") {
                    val fresh = newFromFriends(margins, items, collections, scope)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (option in MarginFilter.entries) {
                            val news = fresh?.takeIf { option == MarginFilter.Shared }?.let { " · ${it.count} new" }.orEmpty()
                            FilterChip(selected = filter == option, onClick = { filterName = option.name },
                                label = { Text(option.title + news) },
                                leadingIcon = if (filter == option) ({ Icon(Icons.Outlined.Check, null) }) else null)
                        }
                    }
                }
                if (shown.isNotEmpty()) item("order") {
                    Text(if (filter == MarginFilter.Shared) "Newest arrivals first · Margins in play order" else "Newest first · Margins in play order",
                        style = MaterialTheme.typography.bodySmall, color = MarginTheme.colors.secondaryText)
                }
                if (filter == MarginFilter.Mine) newFromFriends(margins, items, collections, scope)?.let { news ->
                    item("news") {
                        Text("${news.text} ›", Modifier.fillMaxWidth().touchTarget.clickable {
                            if (news.itemId != null) navigator.openItem(news.itemId) else filterName = MarginFilter.Shared.name
                        }.padding(vertical = 12.dp), style = MaterialTheme.typography.titleSmall)
                        HorizontalDivider()
                    }
                }
                if (shown.isEmpty()) item("empty") {
                    Empty(filter, hasAny = margins.any { !it.isFriends }, filtered = query.isNotEmpty() || scope != MarginScope.Everything,
                        clear = { query = ""; scopeKey = ""; filterName = MarginFilter.Mine.name },
                        listen = {
                            if (services.player.state.value.itemId != null) navigator.openNowPlaying() else navigator.openAdd()
                        })
                }
                actions.problem?.let { problem ->
                    item("action-error") { Text(problem, Modifier.semantics { liveRegion = LiveRegionMode.Assertive }) }
                }
                exporter.error?.let { problem ->
                    item("export-error") { Text(problem, Modifier.semantics { liveRegion = LiveRegionMode.Assertive }) }
                }
                for (group in shown) {
                    item("head-${group.itemId}") {
                        GroupHeading(group, inLibrary = items.any { it.id == group.itemId },
                            open = { navigator.openItem(group.itemId) },
                            share = if (filter == MarginFilter.Shared) null else ({ navigator.openShare(group.itemId) }),
                            export = if (filter == MarginFilter.Shared) null else ({ exporter.item(group.itemId) }))
                        if (filter != MarginFilter.Shared) {
                            val answered = margins.filter { it.itemId == group.itemId && it.isFriends }.mapTo(mutableSetOf()) { it.id }
                            val replies = group.rows.filter { it.margin.replyToId in answered }
                            if (replies.isNotEmpty()) {
                                val names = margins.filter { it.id in replies.map { r -> r.margin.replyToId } }
                                    .map { friendName(it.senderName) }.distinct()
                                val name = names.singleOrNull()?.takeIf { it != "A friend" }
                                Button(onClick = { navigator.openShare(group.itemId, replies.map { it.margin.id }) },
                                    Modifier.fillMaxWidth().touchTarget) {
                                    Text(if (name != null) "Share replies with $name" else "Share your replies")
                                }
                            }
                        }
                    }
                    items(group.rows, key = { "row-${it.margin.id}" }) { row(it, 2) }
                    val total = margins.count { it.itemId == group.itemId }
                    item("all-${group.itemId}") {
                        TextButton(onClick = { reading = group.itemId }, Modifier.touchTarget) { Text("Read all $total ›") }
                    }
                }
            }
        }
    }
}

/** The chapter a Margin sits in: the last one that starts at or before it. */
internal fun chapterAt(chapters: List<Chapter>?, margin: Margin): String? {
    val time = margin.place.mediaTimeMs
    val char = margin.place.charStart
    return chapters.orEmpty().lastOrNull { chapter ->
        (time != null && chapter.startMs != null && chapter.startMs!! <= time) ||
            (char != null && chapter.charStart != null && chapter.charStart!! <= char)
    }?.title
}

private fun keyOf(scope: MarginScope) = when (scope) {
    MarginScope.Everything -> ""
    is MarginScope.Item -> "i:${scope.itemId}"
    is MarginScope.Collection -> "c:${scope.collectionId}"
}

private fun scopeFrom(key: String) = when {
    key.startsWith("i:") -> MarginScope.Item(key.drop(2))
    key.startsWith("c:") -> MarginScope.Collection(key.drop(2))
    else -> MarginScope.Everything
}

@Composable
private fun ScopeRow(
    scope: MarginScope, items: List<LibraryItem>, collections: List<ItemCollection>, count: String, select: (MarginScope) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    val title = when (scope) {
        MarginScope.Everything -> "Everything"
        is MarginScope.Item -> items.find { it.id == scope.itemId }?.title ?: "Untitled"
        is MarginScope.Collection -> collections.find { it.id == scope.collectionId }?.name ?: "Collection"
    }
    fun choose(next: MarginScope) { open = false; select(next) }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.weight(1f)) {
            TextButton(onClick = { open = true }, Modifier.touchTarget) {
                Text(title, Modifier.weight(1f, fill = false), maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                Icon(Icons.Outlined.UnfoldMore, "Change what's shown")
            }
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                DropdownMenuItem({ Text("Everything") }, { choose(MarginScope.Everything) })
                if (collections.isNotEmpty()) {
                    HorizontalDivider()
                    for (c in collections) DropdownMenuItem({ Text("Collection: ${c.name}") }, { choose(MarginScope.Collection(c.id)) })
                }
                HorizontalDivider()
                for (item in items) DropdownMenuItem({ Text(item.title) }, { choose(MarginScope.Item(item.id)) })
            }
        }
        Text(count, style = MaterialTheme.typography.bodySmall, color = MarginTheme.colors.secondaryText)
    }
}

@Composable
private fun GroupHeading(group: MarginGroup, inLibrary: Boolean, open: () -> Unit, share: (() -> Unit)?, export: (() -> Unit)?) {
    Row(Modifier.fillMaxWidth().padding(top = 16.dp), verticalAlignment = Alignment.Top) {
        Column(
            Modifier.weight(1f).touchTarget
                .then(if (inLibrary) Modifier.clickable(onClickLabel = "Open it", onClick = open) else Modifier)
                .semantics(mergeDescendants = true) { heading() },
        ) {
            Text(if (inLibrary) "${group.title} ›" else group.title, style = MaterialTheme.typography.titleMedium)
            Text(if (inLibrary) itemLine(group.count, group.newCount, group.newest) else "Not in your Library",
                style = MaterialTheme.typography.bodySmall, color = MarginTheme.colors.secondaryText)
        }
        if (export != null) IconButton(onClick = export) { Icon(Icons.Outlined.Description, "Export Margins from ${group.title}") }
        if (share != null) IconButton(onClick = share) { Icon(Icons.Outlined.IosShare, "Share Margins from ${group.title}") }
    }
}

@Composable
private fun Empty(filter: MarginFilter, hasAny: Boolean, filtered: Boolean, clear: () -> Unit, listen: () -> Unit) {
    val none = filter == MarginFilter.Mine && !hasAny
    val (title, detail) = when {
        none -> "No Margins yet" to "While listening, record or write what you want to remember."
        filter == MarginFilter.Shared && !filtered -> "No shared Margins" to
            "When a friend sends you Margins, they show here under the episode or article they're on."
        else -> "Nothing in this view" to "Try a different search or filter."
    }
    Column(Modifier.fillMaxWidth().padding(vertical = 32.dp), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(title, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
        Text(detail, color = MarginTheme.colors.secondaryText, textAlign = TextAlign.Center)
        if (none) Button(onClick = listen, Modifier.touchTarget) { Text("Choose something to play") }
        else if (filtered || filter != MarginFilter.Shared) TextButton(onClick = clear, Modifier.touchTarget) { Text("Clear search and filters") }
    }
}

/** Every Margin of one item in full, own and friends', as one conversation (#5685). */
@Composable
internal fun ReadingView(title: String, rows: List<ThreadRow>, onBack: () -> Unit, row: @Composable (ThreadRow) -> Unit) {
    Surface(Modifier.fillMaxSize(), color = MarginTheme.colors.bone) {
        Column {
            ScreenBar(title, onBack)
            LazyColumn(Modifier.padding(horizontal = 16.dp)) {
                item { Text(countText(rows.size), color = MarginTheme.colors.secondaryText) }
                items(rows, key = { it.margin.id }) { row(it) }
            }
        }
    }
}
