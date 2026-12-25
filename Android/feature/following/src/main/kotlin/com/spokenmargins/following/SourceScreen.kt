package com.spokenmargins.following

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.*
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.map

/** One followed show, or one reading list. */
@Composable
fun SourceScreen(services: Services, navigator: Navigator, sourceId: String) {
    val following = services.following
    val work = remember(following) { FollowingWork.of(following) }
    val source by remember(following, sourceId) {
        following.sources.map { all -> all.firstOrNull { it.id == sourceId } }.catch { emit(null) }
    }.collectAsState(null)
    var wasPaperList by rememberSaveable { mutableStateOf(false) }
    if (source?.isPaperList == true) wasPaperList = true
    Box(Modifier.fillMaxSize()) {
        if (wasPaperList) PaperListPage(services, navigator, work, sourceId)
        else ShowPage(services, navigator, work, sourceId)
        MessageHost(work, Modifier.align(Alignment.BottomCenter))
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun ShowPage(services: Services, navigator: Navigator, work: FollowingWork, sourceId: String) {
    val following = services.following
    var loaded by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    val show by remember(following, sourceId) {
        following.show(sourceId).map { loaded = true; it }.catch { failure = it.message; emit(null) }
    }.collectAsState(null)
    val collections by remember(following) { following.collections.catch { emit(emptyList()) } }.collectAsState(emptyList())
    val busy by work.busy.collectAsState()
    var hearLess by remember { mutableStateOf<Pair<Boolean, String?>>(false to null) }
    var choosingCollections by remember { mutableStateOf(false) }
    var showSkipped by rememberSaveable { mutableStateOf(false) }

    DisposableEffect(sourceId) {
        work.run { following.markSeen(sourceId) }
        onDispose { work.run { following.leave(sourceId) } }
    }

    fun unfollow() = work.run {
        work.say(following.unfollow(sourceId))
        navigator.back()
    }

    Page("", { navigator.back() }) { modifier ->
        val detail = show
        if (detail == null) {
            if (failure != null) EmptyState("This show couldn't be read", failure.orEmpty(), modifier)
            else if (loaded) EmptyState("Not followed", "You don’t follow this show any more.", modifier)
            return@Page
        }
        val source = detail.source
        val listed = detail.episodes.filterNot { it.isSetAside }
        val skipped = detail.episodes.filter { it.isSetAside }
        PullToRefreshBox("refresh" in busy, { work.run("refresh") { following.refresh(force = true) } }, modifier) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 96.dp)) {
                item("header") {
                    Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                        Artwork(source.title, source.artworkURL, 72.dp)
                        Column {
                            Text(source.title, style = MaterialTheme.typography.headlineSmall)
                            shortDate(detail.followedAt)?.let { Quiet("Following since $it") }
                            if (source.quiet) Quiet("Quiet")
                        }
                    }
                }
                item("settings") {
                    Column {
                        val names = collections.filter { sourceId in it.sourceIds }.joinToString { it.name }
                        ListItem(
                            { Text("Collections") }, supportingContent = { Text(names.ifEmpty { "None" }) },
                            modifier = Modifier.clickable { choosingCollections = true },
                        )
                        ListItem(
                            { Text("Hear less") }, supportingContent = { Text(detail.hearLessSummary) },
                            modifier = Modifier.clickable { hearLess = true to null },
                        )
                        Text("New episodes", Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.labelLarge)
                        Column(Modifier.selectableGroup()) {
                            for ((everything, label) in listOf(false to "Let me pick", true to "Add everything new")) Row(
                                Modifier.fillMaxWidth().heightIn(min = 48.dp)
                                    .selectable(detail.autoAdd == everything, role = Role.RadioButton) {
                                        work.run { following.setAutoAdd(sourceId, everything) }
                                    }
                                    .padding(horizontal = 16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                RadioButton(detail.autoAdd == everything, null)
                                Text(label)
                            }
                        }
                        TextButton(::unfollow, Modifier.padding(horizontal = 8.dp)) {
                            Text("Unfollow ${source.title.take(32)}", color = MaterialTheme.colorScheme.error)
                        }
                    }
                }
                detail.episodes.firstOrNull { it.id == detail.upNextId }?.let { next ->
                    item("next") {
                        Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text("Up next", style = MaterialTheme.typography.labelLarge)
                                Text(next.title, style = MaterialTheme.typography.titleLarge, color = MaterialTheme.colorScheme.onSurface)
                                next.summary?.let { Text(it, maxLines = 4) }
                                Button({
                                    work.run(next.id) {
                                        services.player.play(next.itemId ?: following.addToLibrary(next.id))
                                        navigator.openNowPlaying()
                                    }
                                }, enabled = next.id !in busy) { Text(if (next.id in busy) "Adding…" else "Play") }
                            }
                        }
                    }
                }
                item("episodes") {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        SectionTitle("Episodes", Modifier.weight(1f))
                        if (source.newCount > 0) {
                            val new = listed.count { it.isNew }
                            if (new > 0) Box(Modifier.padding(end = 16.dp)) { Badge("$new new") }
                        }
                    }
                }
                if (detail.episodes.isEmpty()) item("none") {
                    Text("No episodes yet. Pull down to look for new ones.", Modifier.padding(16.dp))
                }
                items(listed, key = { it.id }) { episode ->
                    EpisodeRow(episode, services, navigator, work, busy, { hearLess = true to episode.id }, ::unfollow)
                }
                if (skipped.isNotEmpty()) {
                    item("skipped") {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            SectionTitle("Skipped by your rules (${skipped.size})", Modifier.weight(1f))
                            TextButton({ showSkipped = !showSkipped }) { Text(if (showSkipped) "Hide" else "Show") }
                        }
                    }
                    if (showSkipped) items(skipped, key = { it.id }) { episode ->
                        EpisodeRow(episode, services, navigator, work, busy, { hearLess = true to episode.id }, ::unfollow)
                    }
                }
            }
        }
    }
    if (hearLess.first) HearLessSheet(following, work, sourceId, hearLess.second, { hearLess = false to null }, { navigator.back() })
    if (choosingCollections) CollectionsSheet(following, work, sourceId, collections) { choosingCollections = false }
}

/** An episode: tap to add and open it (or open it when it's here); everything else is in its menu. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun EpisodeRow(
    episode: FeedEpisode, services: Services, navigator: Navigator, work: FollowingWork, busy: Set<String>,
    hearLess: () -> Unit, unfollow: () -> Unit,
) {
    val following = services.following
    var menu by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf(false) }
    val adding = episode.id in busy

    fun withItem(then: suspend (String) -> Unit) = work.run(episode.id) {
        then(episode.itemId ?: following.addToLibrary(episode.id))
    }

    Row(
        Modifier.fillMaxWidth()
            .combinedClickable(onClickLabel = "Open", onLongClickLabel = "More", onLongClick = { menu = true }) {
                withItem { navigator.openItem(it) }
            }
            .padding(start = 16.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(episode.title, style = MaterialTheme.typography.titleMedium)
            Quiet(
                details(
                    shortDate(episode.publishedAt), minutes(episode.durationMs),
                    if (adding) "Adding…" else if (episode.itemId != null) "In your Library" else null,
                    episode.skippedWord?.let { "Skipped: about “$it”" },
                ),
            )
            if (episode.isNew || episode.isPick) Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                if (episode.isNew) Badge("New")
                if (episode.isPick) Badge("Pick")
            }
        }
        Box {
            IconButton({ menu = true }) { Icon(Icons.Outlined.MoreVert, "More for ${episode.title}") }
            DropdownMenu(menu, { menu = false }) {
                @Composable
                fun choice(label: String, action: () -> Unit) = DropdownMenuItem({ Text(label) }, { menu = false; action() })
                if (episode.itemId == null) choice(if (episode.isSetAside) "Hear it anyway" else "Add to Library") { withItem {} }
                choice("Add to Queue") { withItem { services.player.setQueue(services.player.state.value.queue + it) } }
                choice("Play now") { withItem { services.player.play(it); navigator.openNowPlaying() } }
                if (episode.itemId == null) {
                    choice("Not this episode") { work.run { work.say(following.dismiss(episode.id)) } }
                    choice("Hear less…", hearLess)
                    choice("Unfollow") { confirming = true }
                }
            }
        }
    }
    HorizontalDivider()
    if (confirming) AlertDialog(
        onDismissRequest = { confirming = false },
        title = { Text("Unfollow this show?") },
        text = { Text("Everything already in your Library will be kept.") },
        confirmButton = { TextButton({ confirming = false; unfollow() }) { Text("Unfollow") } },
        dismissButton = { TextButton({ confirming = false }) { Text("Cancel") } },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PaperListPage(services: Services, navigator: Navigator, work: FollowingWork, sourceId: String) {
    val following = services.following
    var list by remember { mutableStateOf<PaperList?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    var version by remember { mutableIntStateOf(0) }
    val busy by work.busy.collectAsState()
    val browser = LocalUriHandler.current
    LaunchedEffect(sourceId, version) {
        runCatching { following.paperList(sourceId) }.onSuccess { list = it }.onFailure { failure = it.message }
    }

    var menu by remember { mutableStateOf(false) }
    Page("", { navigator.back() }, actions = {
        list?.let { current ->
            Box {
                IconButton({ menu = true }) { Icon(Icons.Outlined.MoreVert, "More for ${current.title}") }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text(if (current.quiet) "Hear as usual" else "Make Quiet") }, {
                        menu = false
                        work.run { work.say(following.setQuiet(sourceId, !current.quiet)); version++ }
                    })
                    DropdownMenuItem({ Text("Unfollow") }, {
                        menu = false
                        work.run { work.say(following.unfollow(sourceId)); navigator.back() }
                    })
                }
            }
        }
    }) { modifier ->
        val current = list
        if (current == null) {
            failure?.let { EmptyState("This list couldn't be read", it, modifier) }
            return@Page
        }
        PullToRefreshBox("refresh" in busy, { work.run("refresh") { following.refresh(force = true); version++ } }, modifier) {
            LazyColumn(Modifier.fillMaxSize()) {
                item {
                    Column(Modifier.padding(16.dp)) {
                        Text(current.title, style = MaterialTheme.typography.headlineSmall)
                        if (current.quiet) Quiet("Quiet")
                    }
                }
                if (current.papers.isEmpty()) item { Text("No papers in this list yet.", Modifier.padding(16.dp)) }
                items(current.papers, key = { it.id }) { paper ->
                    ListItem(
                        headlineContent = { Text(paper.title) },
                        supportingContent = { Text(details(paper.authors, paper.citation)) },
                        trailingContent = {
                            val item = paper.itemId
                            when {
                                item != null -> TextButton({ navigator.openItem(item) }) { Text("In Library") }
                                paper.id in busy -> CircularProgressIndicator(Modifier.size(24.dp))
                                paper.pdfURL != null || paper.hasAbstract -> OutlinedButton({
                                    work.run(paper.id) {
                                        val added = following.addPaper(sourceId, paper.id)
                                        added.webPage?.let(browser::openUri)
                                        version++
                                    }
                                }) { Text("Add") }
                                paper.pageURL != null -> OutlinedButton({ browser.openUri(paper.pageURL!!) }) { Text("Open") }
                            }
                        },
                    )
                    HorizontalDivider()
                }
            }
        }
    }
}
