package com.spokenmargins.clubs

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.spokenmargins.contracts.*
import com.spokenmargins.design.MarginTheme
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** One club: who is in it, what they said about each thing, and the one button that matters now. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ClubScreen(services: Services, navigator: Navigator, clubId: String) {
    val clubs = services.clubs ?: return
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val version by StoreChanges.version.collectAsState()
    var screen by remember(clubId) { mutableStateOf<ClubScreenState?>(null) }
    var progress by remember { mutableStateOf<String?>(null) }
    var pulling by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }
    var sheet by remember { mutableStateOf<OpenSheet?>(null) }
    var confirm by remember { mutableStateOf<Confirm?>(null) }
    val snackbar = remember { SnackbarHostState() }

    suspend fun read() = clubs.quietly { screen = screen(clubId) }
    fun say(text: String) { scope.launch { snackbar.showSnackbar(text) } }
    fun act(block: suspend () -> Unit) {
        scope.launch {
            attempt(block)?.let { say(it) }
            reload++
        }
    }
    suspend fun check(pull: Boolean) {
        val watching = scope.launch {
            while (true) {
                delay(500)
                clubs.quietly { progress = progress(clubId) }
            }
        }
        try {
            clubs.quietly { check(clubId, pull) }
        } finally {
            watching.cancel()
            progress = null
        }
    }

    LaunchedEffect(clubId, version, reload) { read() }
    LifecycleResumeEffect(clubId) {
        val job = scope.launch {
            clubs.quietly { refresh() }
            read()
            check(pull = false)
            read()
        }
        onPauseOrDispose { job.cancel() }
    }

    val state = screen
    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
        contentWindowInsets = WindowInsets(0),
        topBar = {
            TopAppBar(
                title = {},
                windowInsets = WindowInsets(0),
                navigationIcon = {
                    IconButton(onClick = navigator::back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
                },
                actions = {
                    if (state?.showsMenu == true) ClubMenu(
                        state,
                        onInvite = { state.link?.let { context.shareInvite(state.inviteMessage, it) } },
                        onPost = { sheet = OpenSheet.Post },
                        onMute = { act { clubs.setMuted(clubId, !state.muted) } },
                        onReport = { sheet = OpenSheet.Report(null) },
                        onLeave = { confirm = Confirm.Leave },
                    )
                },
            )
        },
        bottomBar = {
            val pinned = state?.pinned
            if (pinned != null && pinned.kind != "none") Box(Modifier.fillMaxWidth().padding(16.dp)) {
                PrimaryButton(pinned.title, pinned.enabled) {
                    when (pinned.kind) {
                        "postNew", "postYours" -> sheet = OpenSheet.Post
                        "invite" -> state.link?.let { context.shareInvite(state.inviteMessage, it) }
                        "startNew" -> sheet = OpenSheet.Start
                    }
                }
            }
        },
    ) { padding ->
        PullToRefreshBox(
            isRefreshing = pulling,
            onRefresh = {
                pulling = true
                scope.launch {
                    try {
                        check(pull = true)
                        read()
                    } finally {
                        pulling = false
                    }
                }
            },
            modifier = Modifier.padding(padding).fillMaxSize(),
        ) {
            if (state != null) ClubContent(
                state, progress,
                onBanner = { kind ->
                    if (kind == "agree") sheet = OpenSheet.Agree
                    else if (kind == "ended") act { clubs.leave(clubId); navigator.back() }
                },
                onItem = { itemId -> act { services.player.play(itemId); navigator.openNowPlaying() } },
                onPlay = { itemId, entry ->
                    act {
                        services.player.play(itemId, MarginPlace(entry.mediaTimeMs, entry.charStart))
                        services.player.playMargin(entry.key)
                    }
                },
                onHide = { confirm = Confirm.HideMargin(it) },
                onHideSender = { confirm = Confirm.HideSender(it) },
                onReport = { sheet = OpenSheet.Report(it) },
            )
        }
    }

    when (val open = sheet) {
        OpenSheet.Post -> PostSheet(clubs, clubId, onDismiss = { sheet = null; reload++ }) { confirmation ->
            sheet = null
            reload++
            confirmation?.let(::say)
        }
        OpenSheet.Start -> StartClubSheet(clubs, onDismiss = { sheet = null }) { club ->
            sheet = null
            context.shareInvite(club.inviteMessage, club.link)
            navigator.openClub(club.clubId)
        }
        OpenSheet.Agree -> AgreeSheet(clubs, onDismiss = { sheet = null }) {
            sheet = null
            scope.launch { check(pull = true); read() }
        }
        is OpenSheet.Report -> ReportSheet(clubs, clubId, open.entry, onDismiss = { sheet = null }) { banner ->
            sheet = null
            say(banner)
            scope.launch { if (open.entry == null) check(pull = true); read() }
        }
        null -> {}
    }

    val asked = confirm
    if (asked != null && state != null) {
        val (title, message, button) = when (asked) {
            Confirm.Leave -> Triple(state.leaveTitle, state.leaveMessage, "Leave")
            is Confirm.HideMargin -> Triple("Hide this Margin", clubs.words.hideMarginMessage, "Hide this Margin")
            is Confirm.HideSender -> Triple("Hide this sender", state.hideSenderMessage, "Hide this sender")
        }
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text(title) },
            text = { Text(message) },
            confirmButton = {
                TextButton(onClick = {
                    confirm = null
                    act {
                        when (asked) {
                            Confirm.Leave -> { clubs.leave(clubId); navigator.back() }
                            is Confirm.HideMargin -> clubs.hideMargin(asked.entry.layerId!!, asked.entry.id)
                            is Confirm.HideSender -> clubs.hideSender(asked.entry.layerId!!)
                        }
                    }
                }) { Text(button) }
            },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text("Cancel") } },
        )
    }
}

private sealed interface OpenSheet {
    data object Post : OpenSheet
    data object Start : OpenSheet
    data object Agree : OpenSheet
    data class Report(val entry: ClubEntry?) : OpenSheet
}

private sealed interface Confirm {
    data object Leave : Confirm
    data class HideMargin(val entry: ClubEntry) : Confirm
    data class HideSender(val entry: ClubEntry) : Confirm
}

@Composable
private fun ClubMenu(
    state: ClubScreenState, onInvite: () -> Unit, onPost: () -> Unit, onMute: () -> Unit, onReport: () -> Unit, onLeave: () -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    IconButton(onClick = { open = true }) { Icon(Icons.Outlined.MoreVert, contentDescription = "Club options") }
    DropdownMenu(open, onDismissRequest = { open = false }) {
        fun pick(action: () -> Unit) { open = false; action() }
        if (state.menuInvite) DropdownMenuItem({ Text("Invite friends") }, { pick(onInvite) })
        if (state.menuPost) DropdownMenuItem({ Text("Post Margins…") }, { pick(onPost) })
        DropdownMenuItem({ Text(if (state.muted) "Unmute this club" else "Mute this club") }, { pick(onMute) })
        DropdownMenuItem({ Text("Report this club…") }, { pick(onReport) })
        DropdownMenuItem({ Text("Leave club") }, { pick(onLeave) })
    }
}

@Composable
internal fun ClubContent(
    state: ClubScreenState,
    progress: String?,
    onBanner: (String) -> Unit,
    onItem: (String) -> Unit,
    onPlay: (String, ClubEntry) -> Unit,
    onHide: (ClubEntry) -> Unit,
    onHideSender: (ClubEntry) -> Unit,
    onReport: (ClubEntry) -> Unit,
) {
    val colors = MarginTheme.colors
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (!state.present) {
            item { Text("You're no longer in this club.") }
            return@LazyColumn
        }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(state.eyebrow, style = MaterialTheme.typography.labelLarge, color = colors.ochreText)
                Text(state.name, Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineMedium)
                if (!state.empty) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (state.faces.isNotEmpty()) Faces(state.faces)
                    Text(state.peopleLine, color = colors.secondaryText)
                }
            }
        }
        state.banner?.let { banner ->
            item {
                Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = colors.softGreen, contentColor = colors.text)) {
                    Column(Modifier.padding(14.dp).fillMaxWidth()) {
                        Text(progress?.takeIf { banner.kind == "joining" } ?: banner.text)
                        banner.action?.let { TextButton(onClick = { onBanner(banner.kind) }) { Text(it) } }
                    }
                }
            }
        }
        if (progress != null && state.banner == null) item { Text(progress, color = colors.secondaryText) }
        if (state.empty) item {
            Column(Modifier.fillMaxWidth().padding(vertical = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                EmptySeats()
                Spacer(Modifier.height(12.dp))
                Text(state.emptyTitle, style = MaterialTheme.typography.titleMedium)
                Text(state.emptyNote, style = MaterialTheme.typography.bodyMedium, color = colors.secondaryText)
            }
        }
        for (thread in state.threads) {
            item(key = "item:" + thread.itemId) {
                Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(thread.title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium)
                        if (thread.line.isNotEmpty()) Text(thread.line, style = MaterialTheme.typography.bodyMedium, color = colors.secondaryText)
                    }
                    IconButton(onClick = { onItem(thread.itemId) }) {
                        Icon(Icons.Outlined.PlayArrow, contentDescription = "Play ${thread.title}")
                    }
                }
            }
            items(thread.entries, key = { "margin:" + thread.itemId + it.key }) { entry ->
                EntryRow(entry, onPlay = { onPlay(thread.itemId, entry) }, onHide, onHideSender, onReport)
            }
        }
    }
}

/** The listener's own seat and three empty ones. The words under it say the same thing to TalkBack. */
@Composable
private fun EmptySeats() {
    val colors = MarginTheme.colors
    Row(Modifier.clearAndSetSemantics {}, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(56.dp).background(colors.evergreen, CircleShape), contentAlignment = Alignment.Center) {
            Text("You", color = colors.bone, maxLines = 1, style = MaterialTheme.typography.labelLarge)
        }
        repeat(3) {
            Box(Modifier.size(56.dp).drawBehind {
                drawCircle(
                    colors.secondaryText, radius = size.minDimension / 2 - 1.dp.toPx(),
                    style = Stroke(2.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 5.dp.toPx()))),
                )
            })
        }
    }
}

/** A tap on ▶ plays from that moment; a long press holds what can be done about a friend's Margin. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun EntryRow(
    entry: ClubEntry, onPlay: () -> Unit, onHide: (ClubEntry) -> Unit, onHideSender: (ClubEntry) -> Unit, onReport: (ClubEntry) -> Unit,
) {
    val colors = MarginTheme.colors
    var menu by remember { mutableStateOf(false) }
    val body = entry.words ?: entry.spokenLength?.let { "Voice Margin, $it" } ?: "Voice Margin"
    Box {
        Row(
            Modifier.fillMaxWidth().background(colors.panel, MaterialTheme.shapes.medium)
                .drawBehind { drawRect(colors.ochre, size = Size(4.dp.toPx(), size.height)) }
                .combinedClickable(
                    onClickLabel = "Play from here", onClick = onPlay,
                    onLongClickLabel = "More options", onLongClick = { if (!entry.isOwn) menu = true },
                )
                .padding(start = 16.dp, top = 10.dp, bottom = 10.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    // Unread is a dot and the word "New", so it never rests on colour.
                    if (entry.isNew) Box(Modifier.size(8.dp).background(colors.evergreen, CircleShape).clearAndSetSemantics {})
                    Text(entry.name, style = MaterialTheme.typography.titleMedium)
                    if (entry.isNew) Text("New", style = MaterialTheme.typography.labelMedium, color = colors.evergreen)
                }
                Text(entry.momentLine, style = MaterialTheme.typography.bodySmall, color = colors.secondaryText)
                Text(body)
            }
            IconButton(onClick = onPlay, Modifier.semantics { contentDescription = "Play ${entry.name}'s Margin" }) {
                Icon(Icons.Outlined.PlayArrow, contentDescription = null)
            }
        }
        DropdownMenu(menu, onDismissRequest = { menu = false }) {
            fun pick(action: (ClubEntry) -> Unit) { menu = false; action(entry) }
            DropdownMenuItem({ Text("Play from here") }, { menu = false; onPlay() })
            if (entry.layerId != null) DropdownMenuItem({ Text("Hide this Margin") }, { pick(onHide) })
            if (entry.canHideSender && entry.layerId != null) DropdownMenuItem({ Text("Hide this sender") }, { pick(onHideSender) })
            DropdownMenuItem({ Text("Report this Margin…") }, { pick(onReport) })
        }
    }
}
