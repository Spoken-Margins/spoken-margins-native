package com.spokenmargins.firstrun

import android.content.ClipboardManager
import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Article
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material.icons.outlined.PictureAsPdf
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Podcasts
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.Pasted
import com.spokenmargins.contracts.openClubInvite
import com.spokenmargins.contracts.EpisodeChoice
import com.spokenmargins.contracts.GuideState
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SourceCandidate
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

internal enum class Step { Pick, Podcast, Article, Document }

private enum class Tile(val step: Step?, val title: String, val footnote: String, val icon: ImageVector, val needsInternet: Boolean) {
    Podcast(Step.Podcast, "A podcast", "Pick a show", Icons.Outlined.Podcasts, true),
    Article(Step.Article, "An article", "Paste a link", Icons.Outlined.Article, true),
    Document(Step.Document, "A PDF or doc", "Yours, or a sample", Icons.Outlined.PictureAsPdf, false),
    HowItWorks(null, "How it works", "A short tour", Icons.Outlined.PlayArrow, false),
}

/** "What do you want to hear first?": the screen a new listener opens on, until something plays or they skip. */
@Composable
fun FirstRunScreen(services: Services, navigator: Navigator) = FirstRunScreen(services, navigator, Step.Pick)

@Composable
internal fun FirstRunScreen(services: Services, navigator: Navigator, start: Step, offlineNow: (Context) -> Boolean = ::isOffline) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var step by rememberSaveable { mutableStateOf(start) }
    var guide by remember { mutableStateOf(GuideState()) }
    var arrival by remember { mutableStateOf<LibraryItem?>(null) }
    var looked by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf<String?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var choice by remember { mutableStateOf<ImportResult.Choose?>(null) }
    val offline = remember(step) { offlineNow(context) }

    LaunchedEffect(Unit) {
        guide = runCatching { services.settings.advanceGuide("started") }.getOrDefault(GuideState())
        // Something shared before the first launch is offered first, in place of the question.
        arrival = runCatching { services.library.items.first().maxByOrNull { it.createdAt.orEmpty() } }.getOrNull()
        looked = true
    }

    // Steps that end in text being read aloud.
    val reads = arrival?.kind == ItemKind.Text || step == Step.Article || step == Step.Document
    LaunchedEffect(reads) { if (reads) services.narration.warmUp() }

    suspend fun finish(event: String) {
        runCatching { services.settings.advanceGuide(event) }
        // Leaving matters more than remembering: unsaved, the guide is only offered again.
        runCatching { services.settings.update { it.copy(firstRunDone = true) } }
    }

    fun skip() {
        scope.launch {
            finish("finish")
            navigator.back()
        }
    }

    /** Gets something and plays it. The guide ends here only if nothing gets that far. */
    fun attempt(doing: String, work: suspend () -> Unit) {
        if (working != null) return
        working = doing
        problem = null
        scope.launch {
            try {
                work()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                problem = e.message?.takeIf { it.isNotBlank() } ?: "That didn’t work. Try again."
            }
            working = null
        }
    }

    suspend fun play(itemId: String) {
        services.player.play(itemId)
        finish("soundStarted")
        navigator.back()
        navigator.openNowPlaying()
    }

    suspend fun land(result: ImportResult) {
        when (result) {
            is ImportResult.Added -> play(result.itemId)
            is ImportResult.Packet -> {
                finish("finish")
                navigator.back()
                navigator.openPacket(result.path)
            }
            is ImportResult.Feed -> play(newestEpisodeItem(services, result.url))
            is ImportResult.Failed -> problem = result.message
            is ImportResult.Choose -> choice = result
        }
    }

    BackHandler {
        if (choice != null) {
            choice = null
            problem = null
        } else if (step == Step.Pick) skip() else {
            step = Step.Pick
            problem = null
        }
    }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (step != Step.Pick) IconButton({ step = Step.Pick; problem = null; choice = null }) {
                Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back")
            }
            val eyebrow = guide.eyebrow
            Text(
                eyebrow?.uppercase().orEmpty(), style = MaterialTheme.typography.labelMedium, color = MarginTheme.colors.evergreen,
                modifier = Modifier.weight(1f).semantics { guide.spoken?.let { contentDescription = it } },
            )
            TextButton(::skip, Modifier.heightIn(min = 48.dp).semantics { contentDescription = "Skip the guide" }) {
                Text("Skip", Modifier.clearAndSetSemantics {})
            }
        }
        val card = arrival
        when (step) {
            Step.Pick ->
                if (!looked) Unit
                else if (card != null) Arrival(card, working == null, onPlay = { attempt("Starting…") { play(card.id) } }) { arrival = null }
                else Pick(offline, working == null) { tile ->
                    problem = null
                    val next = tile.step
                    if (next != null) step = next
                    else attempt("Opening the welcome…") { land(importWelcome(context, services)) }
                }
            Step.Podcast -> PodcastStep(services, offline, working == null) { show ->
                attempt("Getting the newest episode…") { play(newestEpisodeItem(services, show.feedURL)) }
            }
            Step.Article -> ArticleStep(offline, working == null) {
                choice = null
                val words = pasted(context)
                val link = linkIn(words)
                if (link == null) problem = "That wasn’t a link. Copy the page’s address, then paste again."
                else attempt("Getting the article…") {
                    when (val found = services.importer.classify(words.orEmpty())) {
                        is Pasted.ClubInvite -> context.openClubInvite(found.link)
                        else -> land(services.importer.import(ImportRequest.Link(link)))
                    }
                }
            }
            Step.Document -> {
                val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
                    if (uri != null) attempt("Opening your file…") { land(services.importer.import(pickedFile(context, uri))) }
                }
                DocumentStep(
                    working == null,
                    onChoose = {
                        picker.launch(arrayOf(
                            "application/pdf", "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                            "application/epub+zip", "text/*"))
                    },
                    onSample = {
                        attempt("Opening the sample…") {
                            val path = copyAsset(context, SAMPLE_PAPER)
                            land(services.importer.import(ImportRequest.File(path, SAMPLE_PAPER, "application/pdf")))
                        }
                    },
                )
            }
        }
        choice?.let { matches ->
            Episodes(matches.episodes, working == null, onCancel = { choice = null; problem = null }) { episode ->
                attempt("Getting the episode…") { land(services.importer.import(ImportRequest.Link(matches.url, episode.audioURL))) }
            }
        }
        working?.let {
            Row(Modifier.semantics { liveRegion = LiveRegionMode.Polite }, verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Text(it, Modifier.padding(start = 12.dp))
            }
        }
        problem?.let {
            Surface(color = MarginTheme.colors.dangerBackground, shape = MaterialTheme.shapes.medium) {
                Text(
                    it, color = MarginTheme.colors.dangerText,
                    modifier = Modifier.fillMaxWidth().padding(12.dp).semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
        }
    }
}

private fun pasted(context: Context): String? =
    context.getSystemService(ClipboardManager::class.java)?.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()

@Composable
private fun Title(text: String) =
    Text(text, style = MaterialTheme.typography.headlineLarge, modifier = Modifier.semantics { heading() })

@Composable
private fun Card(modifier: Modifier = Modifier, onClick: (() -> Unit)? = null, enabled: Boolean = true, content: @Composable ColumnScope.() -> Unit) {
    val border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    val color = MaterialTheme.colorScheme.surfaceContainer
    // Named, or the theme's equal panel colours would make every word in a card the secondary grey.
    val ink = MaterialTheme.colorScheme.onSurface
    if (onClick == null) Surface(modifier, MaterialTheme.shapes.large, color, ink, border = border) { Column(content = content) }
    else Surface(onClick, modifier.semantics { role = Role.Button }, enabled, MaterialTheme.shapes.large, color, ink, border = border) { Column(content = content) }
}

@Composable
private fun Pick(offline: Boolean, enabled: Boolean, onTile: (Tile) -> Unit) {
    Title("What do you want to hear first?")
    if (offline) Card(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}) {
        Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.CloudOff, contentDescription = null)
            Text("Offline. A PDF and How it works still work.", Modifier.padding(start = 10.dp))
        }
    }
    // Large text gets one tile per row, so no word is broken in half.
    val columns = if (LocalDensity.current.fontScale > 1.3f) 1 else 2
    for (pair in Tile.entries.chunked(columns)) {
        Row(Modifier.fillMaxWidth().height(IntrinsicSize.Max), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            for (tile in pair) {
                val needsInternet = offline && tile.needsInternet
                Card(Modifier.weight(1f).fillMaxHeight(), onClick = { onTile(tile) }, enabled = enabled && !needsInternet) {
                    Box(
                        Modifier.fillMaxWidth().height(if (columns == 1) 72.dp else 120.dp).background(MarginTheme.colors.softGreen),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            if (needsInternet) Icons.Outlined.CloudOff else tile.icon, contentDescription = null,
                            tint = MarginTheme.colors.evergreen, modifier = Modifier.size(48.dp),
                        )
                    }
                    Column(Modifier.padding(14.dp)) {
                        Text(tile.title, style = MaterialTheme.typography.titleLarge)
                        Text(
                            if (needsInternet) "Needs internet" else tile.footnote,
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun Arrival(item: LibraryItem, enabled: Boolean, onPlay: () -> Unit, onOther: () -> Unit) {
    Title("You sent this")
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            item.sourceTitle?.let { Text(it, style = MaterialTheme.typography.labelMedium) }
            Text(item.title, style = MaterialTheme.typography.titleLarge)
            Button(
                onPlay, Modifier.fillMaxWidth().heightIn(min = 50.dp).semantics { contentDescription = "Play ${item.title}" }, enabled = enabled,
            ) {
                Icon(Icons.Outlined.PlayArrow, contentDescription = null)
                Text("Play", Modifier.clearAndSetSemantics {})
            }
        }
    }
    TextButton(onOther, Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text("Pick something else") }
}

@Composable
private fun PodcastStep(services: Services, offline: Boolean, enabled: Boolean, onListen: (SourceCandidate) -> Unit) {
    val scope = rememberCoroutineScope()
    var query by rememberSaveable { mutableStateOf("") }
    var shows by remember { mutableStateOf<List<SourceCandidate>?>(null) }
    var searching by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    fun search() {
        val asked = query.trim()
        if (asked.isEmpty() || searching) return
        searching = true
        failed = false
        scope.launch {
            runCatching { services.following.search(asked) }
                .onSuccess { shows = it }
                .onFailure { if (it is CancellationException) throw it; failed = true }
            searching = false
        }
    }

    Title("A podcast")
    if (offline) Text("You’re offline. Connect, then search.")
    OutlinedTextField(
        query, { query = it }, Modifier.fillMaxWidth(), label = { Text("Name of a show") }, singleLine = true,
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search), keyboardActions = KeyboardActions(onSearch = { search() }),
    )
    Button(::search, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = query.isNotBlank() && !searching) {
        Text(if (searching) "Searching…" else "Search")
    }
    if (failed) Text("The search didn’t work. Check your connection and try again.", color = MaterialTheme.colorScheme.error)
    if (shows?.isEmpty() == true) Text("No shows by that name.")
    for (show in shows.orEmpty()) Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(14.dp)) {
            Text(show.title, style = MaterialTheme.typography.titleMedium)
            show.author?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
            OutlinedButton(
                { onListen(show) }, Modifier.heightIn(min = 48.dp).semantics { contentDescription = "Listen to ${show.title}" }, enabled = enabled,
            ) { Text("Listen", Modifier.clearAndSetSemantics {}) }
        }
    }
}

@Composable
private fun ArticleStep(offline: Boolean, enabled: Boolean, onPaste: () -> Unit) {
    Title("An article")
    Text("Copy a page’s link in your browser, then paste it here.")
    if (offline) Text("You’re offline. Connect, then paste.")
    Button(onPaste, Modifier.fillMaxWidth().heightIn(min = 50.dp), enabled = enabled && !offline) {
        Icon(Icons.Outlined.ContentPaste, contentDescription = null)
        Text("Paste", Modifier.padding(start = 8.dp))
    }
    Text(
        "Later, you can save a page without copying: in your browser, tap Share, then Spoken Margins.",
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

/** A link that matches several episodes: nothing is added until one is picked. */
@Composable
private fun Episodes(episodes: List<EpisodeChoice>, enabled: Boolean, onCancel: () -> Unit, onChoose: (EpisodeChoice) -> Unit) {
    Text(
        "Choose the matching episode", style = MaterialTheme.typography.titleLarge,
        modifier = Modifier.semantics { heading(); liveRegion = LiveRegionMode.Polite },
    )
    Text("More than one public episode matches this link.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    for (episode in episodes) Card(Modifier.fillMaxWidth(), onClick = { onChoose(episode) }, enabled = enabled) {
        Column(Modifier.padding(14.dp)) {
            Text(episode.title, style = MaterialTheme.typography.titleMedium)
            val detail = listOfNotNull(episode.showTitle, episode.durationMs?.let(::clock), "${(episode.confidence * 100).toInt()}% match")
            Text(detail.joinToString(" · "), style = MaterialTheme.typography.bodySmall)
        }
    }
    TextButton(onCancel, Modifier.heightIn(min = 48.dp)) { Text("Cancel") }
}

@Composable
private fun DocumentStep(enabled: Boolean, onChoose: () -> Unit, onSample: () -> Unit) {
    Title("A PDF or doc")
    Text("A PDF, Word document, ebook or text file you’re reading.")
    Button(onChoose, Modifier.fillMaxWidth().heightIn(min = 50.dp), enabled = enabled) { Text("Choose a file") }
    Card(Modifier.fillMaxWidth(), onClick = onSample, enabled = enabled) {
        Column(Modifier.padding(14.dp)) {
            Text("Try a sample paper", style = MaterialTheme.typography.titleMedium, color = MarginTheme.colors.evergreen)
            Text("6 pages · no internet needed", style = MaterialTheme.typography.bodySmall)
        }
    }
}
