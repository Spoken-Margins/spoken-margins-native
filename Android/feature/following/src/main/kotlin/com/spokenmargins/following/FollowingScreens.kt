package com.spokenmargins.following

import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.*
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.map

private enum class Over { None, Follow, Browse, Rules, Import }

/**
 * The Following tab: one row per show, newest first, with the Quiet ones folded away at the bottom. [header] is drawn
 * above the rows, also when nothing is followed: the app puts book clubs there.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun FollowingScreen(services: Services, navigator: Navigator, header: @Composable () -> Unit = {}) {
    val following = services.following
    val work = remember(following) { FollowingWork.of(following) }
    var failure by remember { mutableStateOf<String?>(null) }
    val sources by remember(following) {
        following.sources.map<List<FollowedSource>, List<FollowedSource>?> { it }.catch { failure = it.message; emit(null) }
    }.collectAsState(null)
    val collections by remember(following) { following.collections.catch { emit(emptyList()) } }.collectAsState(emptyList())
    val busy by work.busy.collectAsState()
    var over by rememberSaveable { mutableStateOf(Over.None) }
    var chosen by rememberSaveable { mutableStateOf<String?>(null) }
    var showQuiet by rememberSaveable { mutableStateOf(false) }
    var editing by remember { mutableStateOf<SourceCollection?>(null) }
    var membershipFor by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(following) { work.run("refresh-quietly") { following.refresh(force = false) } }

    val collection = collections.firstOrNull { it.id == chosen }
    Box {
        Scaffold(
            topBar = {
                TopAppBar(title = { Text("Following") }, actions = {
                    IconButton({ over = Over.Rules }) { Icon(Icons.Outlined.FilterAlt, "Hear less rules") }
                    IconButton({ over = Over.Follow }) { Icon(Icons.Outlined.Add, "Follow a show") }
                })
            },
            contentWindowInsets = WindowInsets(0),
        ) { padding ->
            PullToRefreshBox(
                isRefreshing = "refresh" in busy,
                onRefresh = { work.run("refresh") { following.refresh(force = true) } },
                modifier = Modifier.padding(padding).fillMaxSize(),
            ) {
                val all = sources
                when {
                    failure != null -> EmptyState("Following couldn't be read", failure.orEmpty())
                    all == null -> Unit
                    all.isEmpty() -> LazyColumn(Modifier.fillMaxSize()) {
                        headerItem(header)
                        item("nothing") {
                            Box(Modifier.fillParentMaxHeight()) {
                                EmptyState(
                                    "You’re not following anything yet",
                                    "Follow a podcast or a writer. Each show is one row here, with how many episodes are new.",
                                ) {
                                    Button({ over = Over.Follow }) { Text("Paste a feed link") }
                                    TextButton({ over = Over.Browse }) { Text("Browse podcasts and writers") }
                                }
                            }
                        }
                    }
                    else -> {
                        val shown = all.filter { collection == null || it.id in collection.sourceIds }
                        val quiet = shown.filter { it.quiet }
                        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 96.dp)) {
                            headerItem(header)
                            if (collections.isNotEmpty()) item("chips") {
                                Chips(collections, collection?.id, { chosen = it }, { editing = it })
                            }
                            if (collection != null && shown.isEmpty()) item("empty") {
                                Text("No shows in ${collection.name} yet. Press and hold a show to add it.", Modifier.padding(16.dp))
                            } else if (shown.isNotEmpty() && quiet.size == shown.size) item("all-quiet") {
                                Text("Every show here is Quiet.", Modifier.padding(16.dp))
                            }
                            items(shown.filterNot { it.quiet }, key = { it.id }) {
                                SourceRow(it, services, navigator, work, busy) { membershipFor = it.id }
                            }
                            if (quiet.isNotEmpty()) {
                                item("quiet") {
                                    Row(
                                        Modifier.fillMaxWidth().clickable { showQuiet = !showQuiet }.heightIn(min = 48.dp)
                                            .padding(horizontal = 16.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Text("Quiet (${quiet.size})", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                                        Icon(
                                            if (showQuiet) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                                            if (showQuiet) "Hide Quiet shows" else "Show Quiet shows",
                                        )
                                    }
                                }
                                if (showQuiet) items(quiet, key = { it.id }) {
                                    SourceRow(it, services, navigator, work, busy) { membershipFor = it.id }
                                }
                            }
                        }
                    }
                }
            }
        }
        MessageHost(work, Modifier.align(Alignment.BottomCenter))
        when (over) {
            Over.None -> Unit
            Over.Follow -> FollowSheet(
                services, work,
                close = { over = Over.None }, browse = { over = Over.Browse }, import = { over = Over.Import },
            )
            Over.Browse -> BrowsePage(services, navigator, work) { over = Over.None }
            Over.Rules -> RulesPage(following, work) { over = Over.None }
            Over.Import -> OpmlPage(following, work) { over = Over.None }
        }
        if (over == Over.Browse || over == Over.Rules || over == Over.Import) MessageHost(work, Modifier.align(Alignment.BottomCenter))
    }

    editing?.let { list ->
        CollectionDialog(
            title = "Edit collection", initial = list.name,
            save = { following.renameCollection(list.id, it) },
            delete = { work.run { following.deleteCollection(list.id) }; chosen = null },
            close = { editing = null },
        )
    }
    membershipFor?.let { id -> CollectionsSheet(following, work, id, collections) { membershipFor = null } }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Chips(lists: List<SourceCollection>, chosen: String?, choose: (String?) -> Unit, edit: (SourceCollection) -> Unit) {
    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FilterChip(chosen == null, { choose(null) }, { Text("All") }, leadingIcon = check(chosen == null))
        for (list in lists) {
            FilterChip(chosen == list.id, { choose(list.id) }, { Text(list.name) }, leadingIcon = check(chosen == list.id))
            if (chosen == list.id) IconButton({ edit(list) }) { Icon(Icons.Outlined.Edit, "Edit collection ${list.name}") }
        }
    }
}

private fun check(selected: Boolean): (@Composable () -> Unit)? =
    if (selected) ({ Icon(Icons.Outlined.Check, null, Modifier.size(FilterChipDefaults.IconSize)) }) else null

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SourceRow(
    source: FollowedSource, services: Services, navigator: Navigator, work: FollowingWork, busy: Set<String>, collections: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    val episode = source.playEpisodeId
    val adding = episode != null && episode in busy

    /** Puts the newest unheard episode in the Library if needed, then hands its id on. */
    fun withItem(then: suspend (String) -> Unit) = work.run(episode ?: source.id) {
        then(source.playItemId ?: services.following.addToLibrary(episode ?: return@run))
    }

    Box {
        Row(
            Modifier.fillMaxWidth()
                .combinedClickable(onClickLabel = "Open ${source.title}", onLongClickLabel = "More", onLongClick = { menu = true }) {
                    navigator.openSource(source.id)
                }
                .padding(horizontal = 16.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Artwork(source.title, source.artworkURL, 56.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(source.title, style = MaterialTheme.typography.titleMedium)
                source.newestTitle?.let { Text(it, maxLines = 2, style = MaterialTheme.typography.bodyMedium) }
                Quiet(
                    details(
                        source.detail ?: shortDate(source.newestAt),
                        if (source.pickCount == 1) "1 pick" else if (source.pickCount > 1) "${source.pickCount} picks" else null,
                        if (adding) "Adding…" else if (source.inLibrary) "In Library" else null,
                    ),
                )
                if (source.newCount > 0) Badge(if (source.newCount > 99) "99+ new" else "${source.newCount} new")
            }
            if (episode != null) {
                IconButton(
                    { withItem { services.player.play(it); navigator.openNowPlaying() } },
                    enabled = !adding,
                ) { Icon(Icons.Outlined.PlayCircle, "Play the newest from ${source.title}") }
            } else {
                Icon(Icons.Outlined.ChevronRight, null)
            }
        }
        DropdownMenu(menu, { menu = false }) {
            if (episode != null) {
                if (!source.inLibrary) DropdownMenuItem({ Text("Add to Library") }, {
                    menu = false
                    withItem {}
                })
                DropdownMenuItem({ Text("Add to Queue") }, {
                    menu = false
                    withItem { services.player.setQueue(services.player.state.value.queue + it) }
                })
            }
            if (!source.isPaperList) DropdownMenuItem({ Text("Collections…") }, { menu = false; collections() })
        }
    }
    HorizontalDivider()
}

/**
 * The header's own row, never less than a dp high. What it holds is often read after the tab is drawn, and a row with no
 * height is not the list's first visible one: the list would stay where it was and the header would arrive above it.
 */
private fun LazyListScope.headerItem(header: @Composable () -> Unit) =
    item("header") { Box(Modifier.heightIn(min = 1.dp)) { header() } }
