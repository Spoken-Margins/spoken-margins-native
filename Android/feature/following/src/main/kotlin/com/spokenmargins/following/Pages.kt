package com.spokenmargins.following

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/** The starter catalog, and search by name. */
@Composable
internal fun BrowsePage(services: Services, navigator: Navigator, work: FollowingWork, close: () -> Unit) {
    val following = services.following
    var query by rememberSaveable { mutableStateOf("") }
    var catalog by remember { mutableStateOf<StarterCatalog?>(null) }
    var results by remember { mutableStateOf<PodcastResults?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var subject by rememberSaveable { mutableStateOf<String?>(null) }
    var followedNow by remember { mutableStateOf(emptySet<String>()) }
    val busy by work.busy.collectAsState()

    LaunchedEffect(following) {
        runCatching { following.catalog() }.onSuccess { catalog = it }.onFailure { problem = "No podcast list: ${it.message}" }
        // The bundled list shows at once; a newer one replaces it when it can be had.
        runCatching { following.catalog(refresh = true) }.onSuccess { catalog = it }
    }
    LaunchedEffect(query) {
        problem = null
        results = null
        if (query.trim().length < 2) return@LaunchedEffect
        // The core waits for a pause in typing before it asks Apple.
        runCatching { following.searchPodcasts(query) }.onSuccess { results = it }
            .onFailure { if (it !is kotlinx.coroutines.CancellationException) problem = it.message }
    }

    fun follow(url: String) = work.run(url) {
        val source = following.follow(url)
        followedNow = followedNow + url
        work.say(followed(following, FollowResult.Followed(source.id, source.title, false)))
    }

    @Composable
    fun followButton(url: String?, title: String, followed: Boolean) {
        when {
            url == null -> Unit
            followed || url in followedNow -> Quiet("Following")
            url in busy -> CircularProgressIndicator(Modifier.size(24.dp))
            else -> OutlinedButton({ follow(url) }, modifier = Modifier.heightIn(min = 48.dp)) {
                Text("Follow")
            }
        }
    }

    Page("Browse", close) { modifier ->
        LazyColumn(modifier, contentPadding = PaddingValues(bottom = 96.dp)) {
            item("search") {
                OutlinedTextField(
                    query, { query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp), singleLine = true,
                    label = { Text("Search shows and episodes") },
                    leadingIcon = { Icon(Icons.Outlined.Search, null) },
                )
            }
            problem?.let { item("problem") { Text(it, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error) } }
            val found = results
            if (query.trim().length >= 2) {
                if (found == null) {
                    if (problem == null) item("searching") { Text("Searching…", Modifier.padding(16.dp)) }
                } else {
                    val shows: () -> Unit = {
                        if (found.shows.isNotEmpty()) item("shows") { SectionTitle("Shows") }
                        items(found.shows.size, key = { "show-$it" }) { index ->
                            val show = found.shows[index]
                            CandidateRow(show.title, details(show.author, show.reason.takeIf { show.feedURL == null }), show.artworkURL) {
                                followButton(show.feedURL, show.title, false)
                            }
                        }
                    }
                    val episodes: () -> Unit = {
                        if (found.episodes.isNotEmpty()) item("episodes") { SectionTitle("Episodes") }
                        items(found.episodes.size, key = { "episode-$it" }) { index ->
                            val episode = found.episodes[index]
                            CandidateRow(
                                episode.title,
                                details(episode.show, shortDate(episode.publishedAt), minutes(episode.durationMs)),
                                episode.artworkURL,
                            ) {
                                IconButton({
                                    work.run(episode.url) { navigator.openItem(following.addFoundEpisode(episode.url)) }
                                }, enabled = episode.url !in busy) { Icon(Icons.Outlined.AddCircleOutline, "Add ${episode.title}") }
                            }
                        }
                    }
                    if (found.showsFirst) { shows(); episodes() } else { episodes(); shows() }
                    if (found.shows.isEmpty() && found.episodes.isEmpty()) item("nothing") { Text("Nothing found.", Modifier.padding(16.dp)) }
                }
            } else {
                catalog?.let { list ->
                    item("subjects") {
                        Row(
                            Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            FilterChip(subject == null, { subject = null }, { Text("Packs") })
                            for (entry in list.subjects) FilterChip(subject == entry.id, { subject = entry.id }, { Text(entry.title) })
                        }
                    }
                    val byId = list.entries.associateBy { it.id }
                    val groups: List<Pair<CatalogPack?, List<CatalogEntry>>> =
                        if (subject == null) list.packs.map { pack -> pack to pack.entryIds.mapNotNull(byId::get) }
                        else listOf(null to list.entries.filter { subject in it.subjects })
                    for ((pack, entries) in groups) {
                        if (pack != null) item("pack-${pack.id}") {
                            Column { SectionTitle(pack.title); Quiet(pack.summary, Modifier.padding(horizontal = 16.dp)) }
                        }
                        items(entries, key = { "${pack?.id}-${it.id}" }) { entry ->
                            CandidateRow(entry.title, details(entry.author, entry.summary), entry.artworkURL) {
                                followButton(entry.feedURL, entry.title, entry.followed)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CandidateRow(title: String, detail: String, artworkURL: String?, action: @Composable () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Artwork(title, artworkURL, 48.dp)
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            if (detail.isNotEmpty()) Quiet(detail)
        }
        action()
    }
}

/** What the listener asked to hear less of, and how to take each back. */
@Composable
internal fun RulesPage(following: FollowingRepository, work: FollowingWork, close: () -> Unit) {
    var rules by remember { mutableStateOf<HearLessRuleList?>(null) }
    var version by remember { mutableIntStateOf(0) }
    LaunchedEffect(version) { rules = runCatching { following.hearLessRules() }.getOrNull() }
    fun change(action: suspend () -> Unit) = work.run {
        action()
        version++
    }

    Page("Hear less", close) { modifier ->
        val list = rules ?: return@Page
        if (list.quiet.isEmpty() && list.hidden.isEmpty() && list.passed.isEmpty() && list.rules.isEmpty()) {
            EmptyState("Nothing here yet", "Shows you make Quiet, words you skip and episodes you pass on are listed here.", modifier)
            return@Page
        }
        @Composable
        fun line(title: String, detail: String?, button: String, action: () -> Unit) {
            ListItem(
                headlineContent = { Text(title) },
                supportingContent = detail?.let { { Text(it) } },
                trailingContent = { TextButton(action) { Text(button) } },
            )
        }
        LazyColumn(modifier) {
            if (list.rules.isNotEmpty()) item { SectionTitle("Words skipped") }
            items(list.rules, key = { it.id }) { rule ->
                ListItem(
                    headlineContent = { Text("“${rule.words}”") },
                    supportingContent = { Text(details(rule.show ?: "Every show", if (rule.isOn) "On" else "Off")) },
                    trailingContent = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Switch(rule.isOn, { change { following.setRuleOn(rule.id, it) } })
                            IconButton({ change { following.deleteRule(rule.id) } }) { Icon(Icons.Outlined.Delete, "Delete ${rule.words}") }
                        }
                    },
                )
            }
            if (list.quiet.isNotEmpty()) item { SectionTitle("Quiet shows") }
            items(list.quiet, key = { it.id }) { show ->
                line(show.title, null, "Hear as usual") { change { following.setQuiet(show.id, false) } }
            }
            if (list.hidden.isNotEmpty()) item { SectionTitle("Hidden shows") }
            items(list.hidden, key = { it.feedKey }) { show ->
                line(show.title, "Not followed, not suggested", "Show again") { change { following.showAgain(show) } }
            }
            if (list.passed.isNotEmpty()) item { SectionTitle("Episodes passed on") }
            items(list.passed, key = { it.feedKey + it.entryKey }) { episode ->
                line(episode.title, null, "Bring back") { change { following.bringBack(episode) } }
            }
        }
    }
}

/** An OPML file from another app: the list is shown before anything is followed. */
@Composable
internal fun OpmlPage(following: FollowingRepository, work: FollowingWork, close: () -> Unit) {
    val context = LocalContext.current
    var path by rememberSaveable { mutableStateOf<String?>(null) }
    var preview by remember { mutableStateOf<OpmlPreview?>(null) }
    var unticked by remember { mutableStateOf(emptySet<String>()) }
    var progress by remember { mutableStateOf<String?>(null) }
    var outcome by remember { mutableStateOf<OpmlImportResult?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var exporting by rememberSaveable { mutableStateOf<String?>(null) }
    var leftOut by rememberSaveable { mutableStateOf(0) }

    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) work.run {
            path = withContext(Dispatchers.IO) {
                File(context.cacheDir, "import.opml").also { file ->
                    context.contentResolver.openInputStream(uri)!!.use { from -> file.outputStream().use { from.copyTo(it) } }
                }.path
            }
        }
    }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/x-opml")) { uri: Uri? ->
        val from = exporting
        if (uri != null && from != null) work.run {
            withContext(Dispatchers.IO) { context.contentResolver.openOutputStream(uri)!!.use { File(from).inputStream().use { input -> input.copyTo(it) } } }
            work.say(Undoable(savedFollowing(leftOut)))
        }
    }
    LaunchedEffect(path) {
        val file = path ?: return@LaunchedEffect
        problem = null
        outcome = null
        preview = runCatching { following.previewOpml(file) }.onFailure { problem = it.message }.getOrNull()
    }

    Page("Import from another app", close) { modifier ->
        val found = preview
        LazyColumn(modifier.padding(horizontal = 16.dp), contentPadding = PaddingValues(bottom = 96.dp)) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        "In your other podcast or RSS app, export your subscriptions as an OPML file. Then choose that file here. " +
                            "You’ll see the list before anything is followed.",
                    )
                    Quiet("Following adds new episodes to Following only. Nothing is added to your Library or downloaded.")
                    Button({ open.launch(arrayOf("*/*")) }) { Text("Choose a file") }
                    OutlinedButton({
                        work.run {
                            val export = following.exportOpml()
                            leftOut = export.withheldPrivate
                            exporting = export.path
                            save.launch("Following.opml")
                        }
                    }) { Text("Export what you follow") }
                    problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                    progress?.let { Text(it) }
                }
            }
            val done = outcome
            if (done != null) {
                item { SectionTitle("Followed ${done.followed} ${if (done.followed == 1) "show" else "shows"}.") }
                items(done.failed) { (show, reason) -> ListItem({ Text(show.title) }, supportingContent = { Text(reason) }) }
            } else if (found != null) {
                val chosen = found.toFollow.filterNot { it.url in unticked }
                item {
                    Column {
                        SectionTitle("${found.toFollow.size} new, ${found.alreadyFollowed} already followed")
                        if (found.listNames.isNotEmpty()) Quiet("Collections in the file: ${found.listNames.joinToString()}")
                        if (found.unusable > 0) Quiet("${found.unusable} lines in the file had no feed link.")
                        Button({
                            val file = path ?: return@Button
                            progress = "Following…"
                            work.run("opml") {
                                try {
                                    outcome = following.importOpml(file, chosen) { at, of -> progress = "Following ${at + 1} of $of…" }
                                } finally {
                                    progress = null
                                }
                            }
                        }, enabled = progress == null && (chosen.isNotEmpty() || found.listNames.isNotEmpty())) {
                            Text("Follow ${chosen.size} ${if (chosen.size == 1) "show" else "shows"}")
                        }
                    }
                }
                items(found.toFollow, key = { it.url }) { show ->
                    val ticked = show.url !in unticked
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 56.dp)
                            .toggleable(ticked, role = Role.Checkbox) { unticked = if (it) unticked - show.url else unticked + show.url },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(16.dp),
                    ) {
                        Checkbox(ticked, null)
                        Text(show.title)
                    }
                }
            }
        }
    }
}

/** What the listener reads once Following.opml is saved, with how many shows it leaves out (#7193). */
internal fun savedFollowing(leftOut: Int): String = when {
    leftOut < 1 -> "Saved what you follow."
    leftOut == 1 -> "Saved what you follow. 1 private feed was left out: its link works like a password."
    else -> "Saved what you follow. $leftOut private feeds were left out: their links work like a password."
}
