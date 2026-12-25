package com.spokenmargins.following

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import com.spokenmargins.contracts.FollowingRepository
import com.spokenmargins.contracts.Undoable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * What the Following screens are doing and last said, shared between them so an Undo offered on a show's screen is
 * still there after unfollowing closes it. Work started here finishes even when the listener leaves the screen.
 */
internal class FollowingWork private constructor() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val message = MutableStateFlow<Undoable?>(null)
    /** Ids being added, followed or refreshed. */
    val busy = MutableStateFlow(emptySet<String>())

    fun run(key: String? = null, work: suspend () -> Unit) {
        if (key != null && key in busy.value) return
        if (key != null) busy.update { it + key }
        scope.launch {
            try {
                work()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                message.value = Undoable(error.message ?: "That didn't work. Try again.")
            } finally {
                if (key != null) busy.update { it - key }
            }
        }
    }

    fun say(undoable: Undoable) {
        if (undoable.message.isNotEmpty()) message.value = undoable
    }

    fun undo(undoable: Undoable) = run { undoable.undo?.invoke() }

    companion object {
        private val byRepository = java.util.WeakHashMap<FollowingRepository, FollowingWork>()
        fun of(repository: FollowingRepository) = byRepository.getOrPut(repository) { FollowingWork() }
    }
}

/** The snackbar that says what just happened, with Undo where it can be taken back. */
@Composable
internal fun MessageHost(work: FollowingWork, modifier: Modifier = Modifier) {
    val host = remember { SnackbarHostState() }
    val message by work.message.collectAsState()
    LaunchedEffect(message) {
        val current = message ?: return@LaunchedEffect
        val result = host.showSnackbar(
            current.message, actionLabel = "Undo".takeIf { current.undo != null }, duration = SnackbarDuration.Long)
        if (result == SnackbarResult.ActionPerformed) work.undo(current)
        work.message.compareAndSet(current, null)
    }
    SnackbarHost(host, modifier)
}

/** A page over the tab, with a back arrow. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun Page(title: String, back: () -> Unit, actions: @Composable RowScope.() -> Unit = {}, content: @Composable (Modifier) -> Unit) {
    androidx.activity.compose.BackHandler(onBack = back)
    Surface {
        Scaffold(topBar = {
            TopAppBar(
                title = { Text(title) },
                navigationIcon = { IconButton(back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") } },
                actions = actions,
            )
        }) { padding -> content(Modifier.padding(padding).fillMaxSize()) }
    }
}

/** A show's picture, with its first letter underneath for when there is none. */
@Composable
internal fun Artwork(title: String, url: String?, size: Dp) {
    Box(
        Modifier.size(size).clip(MaterialTheme.shapes.small).background(MaterialTheme.colorScheme.secondaryContainer)
            .clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        Text(title.firstOrNull(Char::isLetterOrDigit)?.uppercase().orEmpty(), style = MaterialTheme.typography.titleLarge)
        if (url != null) AsyncImage(url, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}

@Composable
internal fun Badge(text: String) {
    Surface(color = MaterialTheme.colorScheme.primary, shape = MaterialTheme.shapes.extraSmall) {
        Text(text, Modifier.padding(horizontal = 6.dp, vertical = 2.dp), style = MaterialTheme.typography.labelSmall)
    }
}

@Composable
internal fun SectionTitle(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier.padding(horizontal = 16.dp, vertical = 8.dp), style = MaterialTheme.typography.titleMedium)
}

@Composable
internal fun Quiet(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
}

@Composable
internal fun EmptyState(title: String, body: String, modifier: Modifier = Modifier, action: @Composable () -> Unit = {}) {
    Column(
        modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(title, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
        Text(body, textAlign = TextAlign.Center)
        action()
    }
}

/** "Dec 20", with the year when it isn't this one. */
internal fun shortDate(iso: String?, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String? {
    val date = iso?.let { runCatching { Instant.parse(it).atZone(zone).toLocalDate() }.getOrNull() } ?: return null
    val pattern = if (date.year == now.atZone(zone).year) "MMM d" else "MMM d, yyyy"
    return DateTimeFormatter.ofPattern(pattern, Locale.getDefault()).format(date)
}

internal fun minutes(durationMs: Long?): String? = durationMs?.takeIf { it > 0 }?.let {
    val total = ((it + 30_000) / 60_000).coerceAtLeast(1)
    if (total < 60) "$total min" else "${total / 60} hr ${total % 60} min"
}

internal fun details(vararg parts: String?) = parts.filterNotNull().filter(String::isNotEmpty).joinToString(" · ")
