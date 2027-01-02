package com.spokenmargins.nowplaying

import com.spokenmargins.design.OneLineName
import com.spokenmargins.contracts.FootnoteOffer
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.draw.alpha
import androidx.compose.foundation.clickable
import androidx.compose.material3.FilterChip
import androidx.compose.material.icons.outlined.Check
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Bedtime
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FastForward
import androidx.compose.material.icons.outlined.FastRewind
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.SkipNext
import androidx.compose.material.icons.outlined.SkipPrevious
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.PrimaryTabRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.TextButton
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.ItemOutline
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.Margin
import com.spokenmargins.contracts.MapChapter
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SleepPreview
import com.spokenmargins.contracts.SleepQuery
import com.spokenmargins.contracts.StoreChanges
import com.spokenmargins.contracts.TranscriptLine
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch

enum class Pane(val label: String) { Now("Now"), Timeline("Timeline"), Margins("Margins") }

private enum class Open { Nothing, Speed, Sleep, Chapters, Queue, Map, Mix }

internal enum class ScreenShape { Upright, Sideways, Wide }

/** How Now Playing is laid out in a window this many dp wide and high. */
internal fun screenShape(width: Float, height: Float): ScreenShape = when {
    width >= 840 && height >= 480 -> ScreenShape.Wide
    width >= 560 && width > height -> ScreenShape.Sideways
    else -> ScreenShape.Upright
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NowPlayingScreen(services: Services, navigator: Navigator, startPane: Pane = Pane.Now) {
    val state by services.player.state.collectAsStateWithLifecycle()
    val itemId = state.itemId
    if (itemId == null) return NothingPlaying(navigator)

    val scope = rememberCoroutineScope()
    val settings by services.settings.settings.collectAsStateWithLifecycle(AppSettings())
    val library by services.library.items.collectAsState(emptyList())
    val margins by remember(itemId) { services.margins.forItem(itemId) }.collectAsState(emptyList())
    val item = library.find { it.id == itemId }
    val kind = item?.kind ?: state.kind

    var outline by remember(itemId) { mutableStateOf(ItemOutline()) }
    var text by remember(itemId) { mutableStateOf<ItemText?>(null) }
    var transcript by remember(itemId) { mutableStateOf(emptyList<TranscriptLine>()) }
    var mapItem by rememberSaveable { mutableStateOf("") }
    var finding by rememberSaveable(itemId) { mutableStateOf(false) }
    var query by rememberSaveable(itemId) { mutableStateOf("") }
    var match by remember(itemId) { mutableStateOf(0) }
    var filter by rememberSaveable(itemId) { mutableStateOf(MarginFilter.All) }
    var mapOutline by remember { mutableStateOf(ItemOutline()) }
    // Reads again when the store changes, such as when chapters arrive after the item was opened.
    val storeVersion by StoreChanges.version.collectAsState()
    LaunchedEffect(itemId, item, storeVersion) {
        outline = runCatching { services.maps.outline(itemId) }.getOrDefault(outline)
        if (kind == ItemKind.Text) text = orNull { services.library.text(itemId) } ?: text
        else transcript = runCatching { services.library.transcript(itemId) }.getOrDefault(transcript)
    }

    var pane by rememberSaveable { mutableStateOf(startPane) }
    var sheet by rememberSaveable { mutableStateOf(Open.Nothing) }
    var folding by remember(itemId) { mutableStateOf(ChapterFolding()) }
    val skim = rememberSkim(services, scope)
    var problem by remember(itemId) { mutableStateOf<String?>(null) }
    // A change the core refuses says so instead of taking the app down.
    fun act(work: suspend () -> Unit) {
        scope.launch { if (orNull(work) == null) problem = "That didn't work." }
    }
    LaunchedEffect(itemId) { skim.cancel() }
    LaunchedEffect(itemId, kind) { if (kind == ItemKind.Text) services.narration.warmUp() }
    // Play from a headset or the notification during a summary ends the reading.
    var sawPause by remember { mutableStateOf(false) }
    LaunchedEffect(skim.card?.reading, state.playing) {
        if (skim.card?.reading != true) sawPause = false
        else if (!state.playing) sawPause = true
        else if (sawPause) skim.cancel()
    }

    val textLength = text?.text?.length ?: item?.textCharacterCount ?: 0
    val position = state.place(kind)
    val chapter = currentChapter(outline.chapters, kind, position)
    val rows = remember(kind, outline, margins) { timelineRows(kind, outline, margins) }
    val found = remember(text, query, finding) { if (finding) matches(text?.text.orEmpty(), query) else emptyList() }
    val here = found.getOrNull(match.coerceIn(0, (found.size - 1).coerceAtLeast(0)))

    fun jump(at: Long) {
        skim.abandon()
        if (kind == ItemKind.Audio) services.player.seekTo(at) else services.player.seekToChar(at.toInt())
    }
    fun jump(to: MapChapter) = jump(to.startMs ?: (to.charStart ?: 0).toLong())

    val actions = object : TimelineActions {
        override fun jump(at: Long) = jump(at)
        override fun hear(at: Long) {
            jump(at)
            services.player.resume()
        }
        override fun playMargin(margin: Margin) {
            skim.abandon()
            services.player.playMargin(margin.id)
        }
        override fun openMargin(margin: Margin) = navigator.openMargin(margin.id)
        override fun share(margin: Margin) = navigator.openShare(itemId, listOf(margin.id))
        override fun star(margin: Margin) = act { services.margins.setStarred(margin.id, !margin.starred) }
        override fun answer(margin: Margin) = navigator.openCapture(replyToId = margin.id)
    }

    @Composable
    fun Bar() = TopBar(
        state, navigator, finished = item?.finished == true, itemId = itemId,
        chapters = { sheet = Open.Chapters }, map = { mapItem = itemId; sheet = Open.Map }, queue = { sheet = Open.Queue },
        find = if (kind == ItemKind.Text) ({ pane = Pane.Now; finding = true }) else null,
        next = state.queue.firstOrNull()?.let { id -> library.find { it.id == id } },
        playNext = { id -> skim.abandon(); act { services.player.play(id) } },
        finish = { act { services.library.setFinished(itemId, it) } },
    )

    @Composable
    fun Tabs(options: List<Pane>, shown: Pane) = PrimaryTabRow(selectedTabIndex = options.indexOf(shown)) {
        for (each in options) Tab(
            selected = shown == each,
            onClick = { pane = each },
            text = { OneLineName(if (each == Pane.Margins && margins.isNotEmpty()) "${each.label} ${margins.size}" else each.label) },
        )
    }

    /** One pane, with what belongs above it. The cards that come and go sit over the pane that [floats]. */
    @Composable
    fun Content(shown: Pane, floats: Boolean, modifier: Modifier) = Column(modifier) {
        if (finding && shown == Pane.Now) FindBar(
            query, { query = it; match = 0 }, match, found.size, { match = it },
            play = { here?.let { jump(it.toLong()); finding = false } }, close = { finding = false },
        )
        if (shown == Pane.Margins && margins.any { it.senderName != null || it.starred }) FlowRow(
            Modifier.padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for (each in MarginFilter.entries) FilterChip(filter == each, { filter = each }, { Text(each.label) },
                leadingIcon = if (filter == each) ({ Icon(Icons.Outlined.Check, contentDescription = null) }) else null)
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            val words = text
            when (shown) {
                Pane.Now -> when {
                    words != null -> ReadingPane(words, state, margins, { jump(it.toLong()) }, actions::openMargin,
                        found = here?.let { it until it + query.length })
                    transcript.isNotEmpty() -> TranscriptPane(transcript, state.positionMs, ::jump)
                    else -> ArtworkPane(state, chapter)
                }
                Pane.Timeline -> TimelinePane(rows, kind, textLength, position, folding, { folding = it }, actions)
                Pane.Margins -> TimelinePane(
                    rows.filterIsInstance<TimelineRow.Note>().filter { filter.keeps(it.margin) }, kind, textLength, position, ChapterFolding(), {}, actions)
            }
            if (floats) Floating(services, state, kind, shown, margins, text, skim, actions, finding, problem, { problem = null },
                Modifier.align(Alignment.BottomCenter))
        }
    }

    @Composable
    fun Controls(modifier: Modifier) = Surface(modifier, color = MarginTheme.colors.panel, contentColor = MarginTheme.colors.text, shadowElevation = 4.dp) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp)) {
            Dock(
                services, navigator, state, kind, settings, outline.chapters, chapter,
                canSkim = outline.chapters.any { it.summary != null && it.scene },
                hasFootnotes = kind == ItemKind.Text && outline.elements.any { it.kind == "cited_footnote" },
                open = { sheet = it }, jump = ::jump, skim = { backward -> skim.start(backward, state, kind) }, abandonSkim = skim::abandon,
            )
        }
    }

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        BoxWithConstraints {
            // At large text sizes the controls scroll inside their own half rather than crowd out what is being read.
            val dockLimit = maxHeight * 0.55f
            val columnWidth = minOf(maxWidth * 0.45f, 360.dp)
            when (screenShape(maxWidth.value, maxHeight.value)) {
                ScreenShape.Upright -> Column(Modifier.fillMaxSize()) {
                    Bar()
                    Tabs(Pane.entries, pane)
                    Content(pane, floats = true, Modifier.weight(1f).fillMaxWidth())
                    Controls(Modifier.fillMaxWidth().heightIn(max = dockLimit))
                }
                // A phone on its side: what is read on the left, the controls in their own column.
                ScreenShape.Sideways -> Row(Modifier.fillMaxSize()) {
                    Column(Modifier.weight(1f)) {
                        Bar()
                        Tabs(Pane.entries, pane)
                        Content(pane, floats = true, Modifier.weight(1f).fillMaxWidth())
                    }
                    Controls(Modifier.width(columnWidth).fillMaxHeight())
                }
                // Room for both: what is playing stays on the left while the Timeline or the Margins are beside it.
                ScreenShape.Wide -> Column(Modifier.fillMaxSize()) {
                    Bar()
                    Row(Modifier.weight(1f)) {
                        Column(Modifier.weight(1f)) {
                            Content(Pane.Now, floats = true, Modifier.weight(1f).fillMaxWidth())
                            Controls(Modifier.fillMaxWidth().heightIn(max = dockLimit))
                        }
                        VerticalDivider()
                        val beside = if (pane == Pane.Margins) Pane.Margins else Pane.Timeline
                        Column(Modifier.weight(1f)) {
                            Tabs(listOf(Pane.Timeline, Pane.Margins), beside)
                            Content(beside, floats = false, Modifier.weight(1f).fillMaxWidth())
                        }
                    }
                }
            }
        }
    }

    if (sheet != Open.Nothing) Sheet({ sheet = Open.Nothing }) {
        when (sheet) {
            Open.Speed -> SpeedSheet(state.speed) { services.player.setSpeed(it); sheet = Open.Nothing }
            Open.Sleep -> SleepSheet(
                sleepRemaining(state), state.sleepEnd(), noun(kind), outline.chapters.size > 1,
                preview = sleepPreview(services, state, kind, outline.chapters, storeVersion),
            ) {
                when (it) {
                    is SleepChoice.Minutes -> services.player.setSleepTimer(it.minutes)
                    is SleepChoice.AtEnd -> if (it.ofChapter) services.player.sleepAtEndOfChapter() else services.player.sleepAtEndOfItem()
                    SleepChoice.Extend -> services.player.extendSleepTimer()
                    SleepChoice.Off -> services.player.setSleepTimer(null)
                }
                sheet = Open.Nothing
            }
            Open.Chapters -> ChaptersSheet(outline.chapters, kind, textLength, chapter?.id) { jump(it); sheet = Open.Nothing }
            Open.Queue -> QueueSheet(
                state.queue, title = { id -> library.find { it.id == id }?.title ?: "An item no longer here" },
                set = services.player::setQueue,
                playNow = { id ->
                    sheet = Open.Nothing
                    act { services.player.play(id) }
                },
            )
            Open.Map -> {
                // The sheet stays with the item it was opened for, even if the queue moves on behind it.
                val target = mapItem
                LaunchedEffect(target, outline) {
                    mapOutline = if (target == itemId) outline else runCatching { services.maps.outline(target) }.getOrDefault(ItemOutline())
                }
                MapSheet(mapOutline, object : MapActions {
                    fun show(changed: ItemOutline) {
                        mapOutline = changed
                        if (target == itemId) outline = changed
                    }
                    override suspend fun build() = show(services.maps.build(target))
                    override suspend fun prompt() = services.maps.prompt(target)
                    override suspend fun paste(response: String) = show(services.maps.paste(target, response))
                    override suspend fun repairPrompt(response: String, error: String) = services.maps.repairPrompt(target, response, error)
                }, target)
            }
            Open.Mix -> MixSheet(state, services.player::setVoiceLevel, services.player::setLowerOtherAudio) {
                services.player.setMix(false)
                sheet = Open.Nothing
            }
            Open.Nothing -> {}
        }
    }
}

private fun noun(kind: ItemKind) = if (kind == ItemKind.Audio) "episode" else "article"

@Composable
private fun NothingPlaying(navigator: Navigator) {
    Column(
        Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text("Nothing is playing", style = MaterialTheme.typography.headlineSmall)
        TextButton(navigator::back) { Text("Back") }
    }
}

@Composable
private fun TopBar(state: PlayerState, navigator: Navigator, finished: Boolean, itemId: String, chapters: () -> Unit,
                   map: () -> Unit, queue: () -> Unit, next: LibraryItem?, playNext: (String) -> Unit, find: (() -> Unit)?, finish: (Boolean) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(navigator::back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
        Column(Modifier.weight(1f)) {
            Text(state.title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (state.subtitle.isNotEmpty()) Text(state.subtitle, style = MaterialTheme.typography.bodySmall,
                color = MarginTheme.colors.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Box {
            IconButton({ menu = true }) { Icon(Icons.Outlined.MoreVert, contentDescription = "More") }
            DropdownMenu(menu, { menu = false }) {
                @Composable
                fun line(words: String, act: () -> Unit) = DropdownMenuItem({ Text(words) }, { menu = false; act() })
                line("Chapters", chapters)
                find?.let { line("Find in text", it) }
                line("Listening Map", map)
                line("Play queue", queue)
                next?.let { item -> line("Next in queue: ${item.title}") { playNext(item.id) } }
                line("Share") { navigator.openShare(itemId) }
                line("About this item") { navigator.openItem(itemId) }
                if (state.kind == ItemKind.Text) line("Voices", navigator::openVoices)
                line(if (finished) "Mark as not finished" else "Mark as finished") { finish(!finished) }
            }
        }
    }
}

/** Cards that come and go on their own. They sit over what is being read, so no control moves when they do. */
@Composable
private fun Floating(services: Services, state: PlayerState, kind: ItemKind, pane: Pane, margins: List<Margin>, text: ItemText?,
                     skim: SkimState, actions: TimelineActions, finding: Boolean, problem: String?, clearProblem: () -> Unit,
                     modifier: Modifier) {
    var dismissed by remember(state.itemId) { mutableStateOf(emptySet<String>()) }
    val playing = margins.find { it.id == state.playingMarginId }
    val arrived = margins.find { it.id == state.arrivedMarginId }
    val near = nearbyMargins(margins, kind, state, text).firstOrNull { it.id !in dismissed }
    Column(modifier.fillMaxWidth().padding(horizontal = 12.dp).padding(bottom = 64.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        state.error?.let { FloatCard(it) {} }
        if (kind == ItemKind.Text && waitedFor(state.buffering)) FloatCard("Getting the voice ready. The first time can take a few seconds.") {}
        problem?.let { FloatCard(it) { TextButton(clearProblem) { Text("OK") } } }
        state.notice?.let { FloatCard(it) { TextButton(services.player::dismissNotice) { Text("OK") } } }
        skim.message?.let { FloatCard(it) { TextButton(skim::cancel) { Text("OK") } } }
        skim.card?.let { card ->
            FloatCard(listOfNotNull(card.plan.title, card.plan.summary).joinToString(". ")) {
                TextButton({ skim.goBack(kind) }) { Text("Go back") }
                if (!card.reading) TextButton(skim::cancel) { Text("Done") }
            }
        }
        if (state.playingMarginId != null) {
            val who = playing?.senderName?.let { "$it's Margin" } ?: "Your Margin"
            FloatCard("Playing $who. ${playing?.text.orEmpty()}".trim()) {
                TextButton(services.player::stopMargin) { Text("Stop") }
                playing?.let { TextButton({ actions.answer(it) }) { Text("Answer") } }
            }
        } else if (arrived != null && arrived.id !in dismissed) {
            // A written Margin of the listener's own that playback has just reached.
            FloatCard("Your Margin: ${arrived.text.orEmpty()}") {
                TextButton({ actions.openMargin(arrived) }) { Text("Open") }
                IconButton({ dismissed = dismissed + arrived.id }) { Icon(Icons.Outlined.Close, contentDescription = "Hide this Margin") }
            }
        } else if (near != null && pane == Pane.Now && skim.card == null && !finding) {
            val who = near.senderName?.let { "Margin from $it" } ?: "Your Margin"
            FloatCard("$who: ${near.text ?: "Voice Margin"}") {
                if (near.audioPath != null) TextButton({ actions.playMargin(near) }) { Text("Play") }
                TextButton({ actions.openMargin(near) }) { Text("Open") }
                IconButton({ dismissed = dismissed + near.id }) { Icon(Icons.Outlined.Close, contentDescription = "Hide this Margin") }
            }
        }
    }
}

@Composable
private fun FloatCard(words: String, buttons: @Composable () -> Unit) {
    Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = MarginTheme.colors.panel, contentColor = MarginTheme.colors.text)) {
        Column(Modifier.padding(start = 12.dp, end = 4.dp, top = 8.dp, bottom = 4.dp)) {
            Text(words, maxLines = 3, overflow = TextOverflow.Ellipsis)
            Row(Modifier.align(Alignment.End), verticalAlignment = Alignment.CenterVertically) { buttons() }
        }
    }
}

private const val SETTLE_MS = 800L

/** Whether [waiting] has gone on long enough to need words, not just the spinner on Play. */
@Composable
private fun waitedFor(waiting: Boolean): Boolean {
    var long by remember { mutableStateOf(false) }
    LaunchedEffect(waiting) {
        long = false
        if (waiting) {
            delay(1_000)
            long = true
        }
    }
    return waiting && long
}

/** Milliseconds until a minute timer pauses, kept current while it shows. */
@Composable
private fun sleepRemaining(state: PlayerState): Long? {
    val ends = state.sleepTimerEndsAtMs ?: return null
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(ends) {
        while (true) {
            now = System.currentTimeMillis()
            delay(5_000)
        }
    }
    return (ends - now).coerceAtLeast(0)
}

/** Asked again every five seconds of playback, and when the queue, the speed or the timer changes. */
@Composable
private fun sleepPreview(services: Services, state: PlayerState, kind: ItemKind, chapters: List<MapChapter>, storeVersion: Any): SleepPreview {
    val remaining = sleepRemaining(state)
    val query = sleepQuery(state, kind, chapters, remaining)
    var preview by remember(state.itemId) { mutableStateOf(SleepPreview()) }
    LaunchedEffect(state.itemId, state.queue, query?.mode, remaining?.div(5_000), state.positionMs / 5_000, state.speed, storeVersion) {
        preview = query?.let { runCatching { services.maps.sleepPreview(it) }.getOrNull() } ?: SleepPreview()
    }
    return preview
}

/** Null when no timer runs. */
internal fun sleepQuery(state: PlayerState, kind: ItemKind, chapters: List<MapChapter>, remainingMs: Long?): SleepQuery? {
    val itemId = state.itemId ?: return null
    val mode = when (state.sleepEnd()) {
        SleepEnd.Chapter -> "chapter"
        SleepEnd.Item -> "item"
        null -> if (remainingMs != null) "minutes" else return null
    }
    val speed = state.speed.toDouble().takeIf { it > 0 } ?: 1.0
    fun seconds(ms: Long) = ms.coerceAtLeast(0) / 1000.0 / speed
    // A chapter of a text has no time until it is narrated, so only a recording says when its chapter ends.
    val chapterEnd = if (kind == ItemKind.Audio) chapters.mapNotNull { it.startMs }.filter { it > state.positionMs }.minOrNull() else null
    return SleepQuery(
        itemId, state.queue, mode,
        secondsLeft = remainingMs?.let { it / 1000.0 },
        currentRemainingSeconds = if (state.durationMs > 0) seconds(state.durationMs - state.positionMs) else null,
        chapterRemainingSeconds = chapterEnd?.let { seconds(it - state.positionMs) },
        speed = speed,
    )
}

@Composable
private fun Dock(services: Services, navigator: Navigator, state: PlayerState, kind: ItemKind, settings: AppSettings,
                 chapters: List<MapChapter>, chapter: MapChapter?, canSkim: Boolean, hasFootnotes: Boolean, open: (Open) -> Unit,
                 jump: (MapChapter) -> Unit, skim: (backward: Boolean) -> Unit, abandonSkim: () -> Unit) {
    val player = services.player
    // The recording buttons sit where the screen before had its play button, so a second tap there, meant to pause,
    // would start a recording. For a moment after this screen opens they don't answer.
    var settled by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        delay(SETTLE_MS)
        settled = true
    }
    fun capture(written: Boolean) {
        if (!settled) return
        abandonSkim()
        navigator.openCapture(written = written)
    }
    // While a finger is on the slider it shows the finger, not the clock.
    var dragging by remember { mutableStateOf(false) }
    var drag by remember { mutableFloatStateOf(0f) }
    val duration = state.durationMs
    val fraction = if (duration > 0) (state.positionMs.toFloat() / duration).coerceIn(0f, 1f) else 0f
    val shownMs = if (dragging) (drag * duration).toLong() else state.positionMs
    // One chip, whether on or off, so no button moves; the level and the rest are in its sheet.
    if (state.mixOffered) MixChip(if (state.mixing) "Mix with other audio: on" else "Mix with other audio", state.mixing) {
        if (!state.mixing) player.setMix(true)
        open(Open.Mix)
    }
    if (hasFootnotes || state.footnote != null) NoteButton(state.footnote, hear = { abandonSkim(); player.hearNote() }, stop = player::stopNote)
    Slider(
        value = if (dragging) drag else fraction,
        onValueChange = { dragging = true; drag = it },
        onValueChangeFinished = { abandonSkim(); player.seekTo((drag * duration).toLong()); dragging = false },
        enabled = duration > 0,
        modifier = Modifier.semantics {
            contentDescription = "Position"
            stateDescription = "${clock(shownMs)} of ${clock(duration)}"
        },
    )
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(clock(shownMs), style = MaterialTheme.typography.labelMedium)
        Text(if (duration > 0) "-${clock(duration - shownMs)}" else "", style = MaterialTheme.typography.labelMedium)
    }

    val index = chapters.indexOf(chapter)
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        IconButton(
            // A few seconds into a chapter, "previous" restarts it, as a music player does.
            onClick = {
                val start = chapter?.let { if (kind == ItemKind.Audio) it.startMs else it.charStart?.toLong() }
                val restart = start != null && state.place(kind) - start > (if (kind == ItemKind.Audio) 3_000 else 200)
                chapters.getOrNull(if (restart) index else index - 1)?.let(jump)
            },
            enabled = index >= 0,
        ) { Icon(Icons.Outlined.SkipPrevious, contentDescription = "Previous chapter") }
        Text(
            chapter?.title ?: "Chapters",
            Modifier.weight(1f).clickable(onClickLabel = "Show chapters") { open(Open.Chapters) }.heightIn(min = 48.dp).padding(vertical = 14.dp),
            style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
        IconButton(onClick = { chapters.getOrNull(index + 1)?.let(jump) }, enabled = index + 1 < chapters.size) {
            Icon(Icons.Outlined.SkipNext, contentDescription = "Next chapter")
        }
    }

    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
        TextButton({ open(Open.Speed) }, Modifier.semantics { contentDescription = "Speed ${speedLabel(state.speed)}" }) {
            Text(speedLabel(state.speed))
        }
        // A text skips by sentence or paragraph, so only a recording's button names seconds.
        SkipButton(Icons.Outlined.FastRewind,
            if (kind == ItemKind.Audio) "Back ${settings.skipBackSeconds} seconds" else "Skip back",
            if (kind == ItemKind.Audio) "${settings.skipBackSeconds}" else "Back") {
            abandonSkim()
            player.skipBack()
        }
        PlayButton(state, Modifier.size(72.dp)) {
            abandonSkim()
            if (state.playing) player.pause() else player.resume()
        }
        SkipButton(Icons.Outlined.FastForward,
            if (kind == ItemKind.Audio) "Forward ${settings.skipForwardSeconds} seconds" else "Skip forward",
            if (kind == ItemKind.Audio) "${settings.skipForwardSeconds}" else "Next") {
            abandonSkim()
            player.skipForward()
        }
        IconButton({ open(Open.Sleep) }) {
            val on = state.sleepTimerEndsAtMs != null || state.sleepEnd() != null
            Icon(Icons.Outlined.Bedtime, contentDescription = if (on) "Sleep timer, on" else "Sleep timer")
        }
    }
    // Its room is kept whether or not a timer runs, so nothing moves when one starts or ends.
    Text(
        sleepWords(sleepRemaining(state), state.sleepEnd(), noun(kind)) ?: " ",
        Modifier.fillMaxWidth(), style = MaterialTheme.typography.labelMedium,
        textAlign = androidx.compose.ui.text.style.TextAlign.End,
    )

    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(
            { capture(written = false) }, Modifier.weight(1f).heightIn(min = 56.dp),
            colors = ButtonDefaults.buttonColors(containerColor = MarginTheme.colors.captureBackground, contentColor = MarginTheme.colors.captureText),
        ) {
            Icon(Icons.Outlined.Mic, contentDescription = null)
            Text("Record a Margin", Modifier.padding(start = 8.dp))
        }
        OutlinedButton({ capture(written = true) }, Modifier.heightIn(min = 56.dp)) {
            Icon(Icons.Outlined.Edit, contentDescription = "Write a Margin")
        }
    }
    if (canSkim) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        TextButton({ skim(true) }) { Text("Skim back") }
        TextButton({ skim(false) }) { Text("Skim ahead") }
    }
}

@Composable
private fun MixChip(words: String, on: Boolean, toggle: () -> Unit) = FilterChip(
    selected = on, onClick = toggle, label = { Text(words) },
    leadingIcon = if (on) ({ Icon(Icons.Outlined.Check, contentDescription = null) }) else null,
)

/** "Hear note" while one is offered and "Stop note" while it is read. It keeps its size when there is neither. */
@Composable
private fun NoteButton(note: FootnoteOffer?, hear: () -> Unit, stop: () -> Unit) {
    val words = if (note?.reading == true) "Stop note ${note.label}" else "Hear note ${note?.label.orEmpty()}"
    TextButton(
        onClick = if (note?.reading == true) stop else hear,
        enabled = note != null,
        modifier = if (note != null) Modifier else Modifier.alpha(0f).clearAndSetSemantics {},
    ) { Text(words, maxLines = 1, overflow = TextOverflow.Ellipsis) }
}

@Composable
private fun SkipButton(icon: androidx.compose.ui.graphics.vector.ImageVector, description: String, seconds: String, onClick: () -> Unit) {
    // Not an IconButton: that clips to its circle, which cuts the corners off the word at large text. Only the ripple is round.
    Box(
        Modifier.size(56.dp).clickable(interactionSource = null, indication = ripple(bounded = false, radius = 28.dp),
            role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(icon, contentDescription = description)
            Text(seconds, style = MaterialTheme.typography.labelSmall)
        }
    }
}

@Composable
private fun PlayButton(state: PlayerState, modifier: Modifier, onClick: () -> Unit) {
    FilledIconButton(onClick, modifier) {
        if (state.buffering) CircularProgressIndicator(
            Modifier.size(28.dp).semantics { contentDescription = "Starting" }, color = MaterialTheme.colorScheme.onPrimary,
        ) else Icon(
            if (state.playing) Icons.Outlined.Pause else Icons.Outlined.PlayArrow,
            contentDescription = if (state.playing) "Pause" else "Play", Modifier.size(36.dp),
        )
    }
}

/** The bar above the tabs while something is loaded. */
@Composable
fun MiniPlayer(services: Services, navigator: Navigator) {
    val state by services.player.state.collectAsStateWithLifecycle()
    val itemId = state.itemId ?: return
    var chapters by remember(itemId) { mutableStateOf(emptyList<MapChapter>()) }
    val items by remember(itemId) { services.library.item(itemId) }.collectAsState(null)
    val storeVersion by StoreChanges.version.collectAsState()
    LaunchedEffect(itemId, items, storeVersion) { chapters = runCatching { services.maps.outline(itemId).chapters }.getOrDefault(chapters) }
    val kind = items?.kind ?: state.kind
    LaunchedEffect(itemId, kind) { if (kind == ItemKind.Text) services.narration.warmUp() }
    val length = if (kind == ItemKind.Audio) state.durationMs else (items?.textCharacterCount ?: 0).toLong()
    val percent = if (length > 0) (state.place(kind) * 100 / length).coerceIn(0, 100) else null
    val line = listOfNotNull(currentChapter(chapters, kind, state.place(kind))?.title, percent?.let { "$it%" }).joinToString(" · ")

    Surface(color = MarginTheme.colors.panel, contentColor = MarginTheme.colors.text, shadowElevation = 4.dp) {
        Column {
            if (percent != null) LinearProgressIndicator({ percent / 100f }, Modifier.fillMaxWidth().semantics { contentDescription = "Progress" })
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).clickable(onClickLabel = "Open Now Playing", onClick = navigator::openNowPlaying).heightIn(min = 56.dp).padding(vertical = 8.dp)) {
                    Text(state.title, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(line, style = MaterialTheme.typography.bodySmall, color = MarginTheme.colors.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                IconButton({ navigator.openCapture() }) { Icon(Icons.Outlined.Mic, contentDescription = "Record a Margin", tint = MarginTheme.colors.coral) }
                PlayButton(state, Modifier.size(48.dp)) { if (state.playing) services.player.pause() else services.player.resume() }
                IconButton(services.player::close, Modifier.padding(start = 4.dp)) { Icon(Icons.Outlined.Close, contentDescription = "Close player") }
            }
        }
    }
}
