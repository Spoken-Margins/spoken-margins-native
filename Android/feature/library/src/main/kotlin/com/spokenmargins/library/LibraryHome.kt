package com.spokenmargins.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Sort
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Collections
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.FilterList
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import kotlinx.coroutines.CancellationException
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.spokenmargins.design.OneLineName
import com.spokenmargins.contracts.LibraryListing
import com.spokenmargins.contracts.LibraryQuery
import com.spokenmargins.contracts.LibraryRepository
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.design.MarginTheme

@Composable
internal fun LibraryHome(services: Services, navigator: Navigator) {
    var openCollection by rememberSaveable { mutableStateOf<String?>(null) }
    var showingTrash by rememberSaveable { mutableStateOf(false) }
    var showingQueue by rememberSaveable { mutableStateOf(false) }
    val snackbar = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()
    val actions = remember(services) { Actions(services, scope, snackbar) }

    val items by services.library.items.collectAsStateWithLifecycle(null)
    val collections by services.library.collections.collectAsStateWithLifecycle(emptyList())
    val margins by services.margins.all.collectAsStateWithLifecycle(emptyList())
    val player by services.player.state.collectAsStateWithLifecycle()
    val rows = remember(items, margins) { rows(items.orEmpty(), margins) }
    val groups = remember(collections, rows) { collectionRows(collections, rows) }
    val base = RowContext(
        playingId = player.itemId.takeIf { player.playing }, loadedId = player.itemId, speed = player.speed,
    )
    var adding by rememberSaveable { mutableStateOf(listOf<String>()) }

    Scaffold(
        contentWindowInsets = WindowInsets(0),
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        Box(Modifier.padding(padding).fillMaxSize()) {
            val group = groups.find { it.collection.id == openCollection }
            when {
                showingQueue -> {
                    BackHandler { showingQueue = false }
                    QueuePage(navigator, actions, queuedRows(player.queue, rows), base) { showingQueue = false }
                }
                showingTrash -> {
                    BackHandler { showingTrash = false }
                    TrashPage(services, actions) { showingTrash = false }
                }
                group != null -> {
                    BackHandler { openCollection = null }
                    CollectionPage(services, navigator, actions, group, base, player.queue, { adding = it }) { openCollection = null }
                }
                else -> LibraryList(
                    services.library, navigator, actions, items == null, rows, groups, base, player.queue,
                    openCollection = { openCollection = it }, openTrash = { showingTrash = true }, openQueue = { showingQueue = true }, addTo = { adding = it },
                )
            }
        }
    }
    if (adding.isNotEmpty()) CollectionSheet(adding, collections, actions::saveCollection) { adding = emptyList() }
}

@Composable
private fun LibraryList(
    library: LibraryRepository,
    navigator: Navigator,
    actions: Actions,
    loading: Boolean,
    rows: List<LibraryRow>,
    groups: List<CollectionRow>,
    base: RowContext,
    queue: List<String>,
    openCollection: (String) -> Unit,
    openTrash: () -> Unit,
    openQueue: () -> Unit,
    addTo: (List<String>) -> Unit,
) {
    val context = LocalContext.current
    var saved by remember { mutableStateOf(QueryStore.load(context)) }
    var search by rememberSaveable { mutableStateOf("") }
    var shared by rememberSaveable { mutableStateOf(LibraryQuery.Shared.All) }
    val query = saved.copy(query = search, shared = shared)
    fun change(next: LibraryQuery) {
        search = next.query
        shared = next.shared
        saved = next.copy(query = "", shared = LibraryQuery.Shared.All)
        QueryStore.save(context, saved)
    }
    var byCollection by remember { mutableStateOf(QueryStore.byCollection(context)) }
    var selecting by rememberSaveable { mutableStateOf(false) }
    var ticked by rememberSaveable { mutableStateOf(listOf<String>()) }
    var overflow by remember { mutableStateOf(false) }

    // The Collections view stands one row for each collection in place of its items; a search or filter lists items.
    val grouped = byCollection && groups.isNotEmpty() && query.query.isBlank() && !hasChosenFilters(query)
    val inCollections = if (grouped) groups.flatMap { g -> g.members.map { it.id } }.toSet() else emptySet()
    // Swift filters and orders. It is asked again when the query or anything about the rows changes; until it
    // answers, the last answer stands.
    // A read that fails keeps the last answer: thrown here it would stop the app.
    val listing by produceState<LibraryListing?>(null, query, rows) {
        value = try {
            library.query(query)
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (failure: Exception) {
            value
        }
    }
    val byId = remember(rows) { rows.associateBy { it.id } }
    val visible = listing?.items.orEmpty().mapNotNull { byId[it.id] }.filterNot { it.id in inCollections }
    val hidden = listing?.finishedHidden ?: 0
    // What's loaded in the player leads, so Continue is one tap from the top.
    val current = visible.find { it.id == base.loadedId }
    val ordered = if (current != null && !selecting) listOf(current) + (visible - current) else visible
    val selectable = ordered.map { it.id }
    val selection = ticked.filter { it in selectable }

    fun endSelecting() {
        selecting = false
        ticked = emptyList()
    }
    BackHandler(selecting) { endSelecting() }

    Column(Modifier.fillMaxSize()) {
        if (selecting) SelectBar(
            selection, selectable, actions,
            selectAll = { ticked = if (selection.size == selectable.size) emptyList() else selectable },
            addTo = { addTo(selection) }, end = ::endSelecting,
        ) else Bar("Library") {
            IconButton(onClick = navigator::openAdd) { Icon(Icons.Outlined.Add, "Add to Library") }
            Box {
                IconButton(onClick = { overflow = true }) { Icon(Icons.Outlined.MoreVert, "Library options") }
                ActionMenu(overflow, { overflow = false }, listOf(
                    MenuAction("Select items", enabled = selectable.isNotEmpty()) { selecting = true },
                    MenuAction("Play queue", run = openQueue),
                    MenuAction("Recently Deleted", run = openTrash),
                ))
            }
        }
        val listState = rememberLazyListState()
        LazyColumn(Modifier.fillMaxSize(), listState, contentPadding = PaddingValues(bottom = 24.dp)) {
            item(key = "controls") {
                Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        search, { change(query.copy(query = it)) }, Modifier.fillMaxWidth(),
                        label = { Text("Search title, source, author, or friend") }, singleLine = true,
                        leadingIcon = { Icon(Icons.Outlined.Search, null) },
                        trailingIcon = {
                            if (search.isNotEmpty()) IconButton(onClick = { change(query.copy(query = "")) }) { Icon(Icons.Outlined.Close, "Clear search") }
                        },
                    )
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FilterMenu(query, listing?.filterTitle ?: "Filter", listing?.filtered == true, ::change)
                        SortMenu(query, ::change)
                    }
                    if (groups.isNotEmpty()) SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                        listOf(true to "Collections", false to "All items").forEachIndexed { index, (value, label) ->
                            SegmentedButton(
                                selected = byCollection == value,
                                onClick = { byCollection = value; QueryStore.setByCollection(context, value) },
                                shape = SegmentedButtonDefaults.itemShape(index, 2),
                            ) { OneLineName(label) }
                        }
                    }
                    if (hasChosenFilters(query)) Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(filterSelections(query).joinToString(" · ").ifEmpty { "Everything" }, Modifier.weight(1f),
                            style = MaterialTheme.typography.bodySmall, color = MarginTheme.colors.secondaryText)
                        TextButton(onClick = { change(LibraryQuery(query = search, sort = query.sort)) }) { Text("Reset filters") }
                    }
                }
            }
            val queued = queuedRows(queue, rows)
            if (queued.isNotEmpty() && !selecting) item(key = "queue") { QueueSummary(queued, openQueue) }
            if (grouped && !selecting) {
                items(groups, key = { "collection:" + it.collection.id }) { group ->
                    CollectionListRow(group, actions) { openCollection(group.collection.id) }
                    HorizontalDivider(color = MarginTheme.colors.border)
                }
            }
            items(ordered, key = { it.id }) { row ->
                val context = base.copy(
                    matched = matchedSenderLine(row, query.query),
                    collectionNames = if (byCollection && !grouped) groups.filter { g -> g.members.any { it.id == row.id } }.map { it.collection.name } else emptyList(),
                )
                val menu = rowActions(row, row.id in queue, actions) { addTo(listOf(row.id)) }
                val content: @Composable () -> Unit = {
                    ItemRow(
                        row, context, open = { navigator.openItem(row.id) }, play = { actions.togglePlay(row.id) }, menu = menu,
                        selected = if (selecting) row.id in selection else null,
                        toggleSelected = { ticked = if (row.id in ticked) ticked - row.id else ticked + row.id },
                        startSelecting = { selecting = true; ticked = listOf(row.id) },
                    )
                }
                if (selecting) content()
                else SwipeRow(row.item.finished, { actions.setFinished(listOf(row.id), !row.item.finished) }, { actions.trash(listOf(row.id)) }, content = content)
                HorizontalDivider(color = MarginTheme.colors.border)
            }
            item(key = "footer") {
                when {
                    loading || listing == null -> Text("Loading your Library…", Modifier.padding(32.dp))
                    rows.isEmpty() -> EmptyState("Your Library is ready", "Add a link, text, document, book, or audiobook to begin.",
                        "Add to Library", navigator::openAdd)
                    ordered.isEmpty() && !grouped && listing?.caughtUp == true -> EmptyState("You’re caught up",
                        "Everything you completed, and your Margins, are still here.", "Show completed") {
                        change(query.copy(listening = LibraryQuery.Listening.Completed))
                    }
                    else -> Column {
                        if (hidden > 0) Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text("$hidden finished hidden", color = MarginTheme.colors.secondaryText)
                            TextButton(onClick = { change(revealingFinished(query)) }) {
                                Text(if (search.isBlank()) "Show" else "Include in search")
                            }
                        }
                        if (ordered.isEmpty() && !grouped) EmptyState("No matches", "Change the search or clear the active filters.",
                            "Reset search and filters") { change(LibraryQuery()) }
                    }
                }
            }
        }
    }
}

@Composable
private fun SelectBar(
    selection: List<String>, selectable: List<String>, actions: Actions, selectAll: () -> Unit, addTo: () -> Unit, end: () -> Unit,
) {
    var more by remember { mutableStateOf(false) }
    Bar(if (selection.isEmpty()) "Select items" else "${selection.size} selected", back = end) {
        TextButton(onClick = selectAll) { Text(if (selection.size == selectable.size && selection.isNotEmpty()) "Clear" else "Select all") }
        IconButton(onClick = { val ids = selection; end(); actions.trash(ids) }, enabled = selection.isNotEmpty()) {
            Icon(Icons.Outlined.Delete, "Move to Recently Deleted")
        }
        Box {
            IconButton(onClick = { more = true }, enabled = selection.isNotEmpty()) { Icon(Icons.Outlined.MoreVert, "Actions for selected") }
            ActionMenu(more, { more = false }, listOf(
                MenuAction("Add to queue") { val ids = selection; end(); actions.queueAppend(ids) },
                MenuAction("Add to collection…", run = addTo),
                MenuAction("Mark as finished") { val ids = selection; end(); actions.setFinished(ids, true) },
                MenuAction("Mark as unfinished") { val ids = selection; end(); actions.setFinished(ids, false) },
            ))
        }
    }
}

@Composable
private fun <T> MenuGroup(title: String, options: List<T>, label: (T) -> String, current: T, pick: (T) -> Unit) {
    Text(title, Modifier.padding(horizontal = 16.dp, vertical = 4.dp).semantics { heading() },
        style = MaterialTheme.typography.labelMedium, color = MarginTheme.colors.secondaryText)
    for (option in options) DropdownMenuItem(
        text = { Text(label(option)) },
        leadingIcon = { RadioButton(option == current, null) },
        onClick = { pick(option) },
        modifier = Modifier.semantics { this.selected = option == current },
    )
}

@Composable
private fun FilterMenu(query: LibraryQuery, title: String, filtered: Boolean, change: (LibraryQuery) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        FilterChip(
            selected = filtered, onClick = { open = true },
            label = { Text(title) },
            leadingIcon = { Icon(Icons.Outlined.FilterList, "Filter Library", Modifier.size(18.dp)) },
            modifier = Modifier.heightIn(min = 48.dp),
        )
        DropdownMenu(open, { open = false }) {
            MenuGroup("Content type", LibraryQuery.Content.entries, { it.title }, query.content) { open = false; change(query.copy(content = it)) }
            MenuGroup("Listening", LibraryQuery.Listening.entries, { it.title }, query.listening) { open = false; change(query.copy(listening = it)) }
            MenuGroup("Offline", LibraryQuery.Offline.entries, { it.title }, query.offline) { open = false; change(query.copy(offline = it)) }
            MenuGroup("Shared Margins", LibraryQuery.Shared.entries, { it.title }, query.shared) { open = false; change(query.copy(shared = it)) }
        }
    }
}

@Composable
private fun SortMenu(query: LibraryQuery, change: (LibraryQuery) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        FilterChip(
            selected = query.sort != LibraryQuery.Sort.RecentlyAdded, onClick = { open = true },
            label = { Text(query.sort.title) },
            leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Sort, "Sort Library", Modifier.size(18.dp)) },
            modifier = Modifier.heightIn(min = 48.dp),
        )
        DropdownMenu(open, { open = false }) {
            MenuGroup("Sort", LibraryQuery.Sort.entries, { it.title }, query.sort) { open = false; change(query.copy(sort = it)) }
        }
    }
}
