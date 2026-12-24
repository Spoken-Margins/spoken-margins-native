package com.spokenmargins.nowplaying

import kotlin.math.roundToInt
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.material3.Slider
import com.spokenmargins.contracts.SleepStrip
import com.spokenmargins.contracts.SleepPreview
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.material.icons.outlined.Bedtime
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.ArrowUpward
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.ItemOutline
import com.spokenmargins.contracts.MapChapter
import com.spokenmargins.contracts.MapRejected
import com.spokenmargins.contracts.PlayerState
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Sheet(close: () -> Unit, content: @Composable () -> Unit) {
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) { content() }
}

@Composable
fun SheetColumn(title: String, content: @Composable () -> Unit) {
    Column(
        Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(start = 24.dp, end = 24.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { heading() })
        content()
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SpeedSheet(speed: Float, pick: (Float) -> Unit) = SheetColumn("Speed") {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for (option in Speeds) FilterChip(
            selected = option == speed,
            onClick = { pick(option) },
            label = { Text(speedLabel(option), Modifier.padding(vertical = 8.dp)) },
            leadingIcon = if (option == speed) ({ Icon(Icons.Outlined.Check, contentDescription = null) }) else null,
        )
    }
}

/** Mix with Other Audio: other apps keep playing, at the listener's choice for this item only. */
@Composable
fun MixSheet(state: PlayerState, setLevel: (Float) -> Unit, setLower: (Boolean) -> Unit, turnOff: () -> Unit) =
    SheetColumn("Mix with Other Audio") {
        val percent = "${(state.voiceLevel * 100).roundToInt()}%"
        Text("Spoken Margins level · $percent")
        Slider(
            value = state.voiceLevel, onValueChange = setLevel,
            modifier = Modifier.semantics {
                contentDescription = "Spoken Margins level"
                stateDescription = percent
            },
        )
        FilterChip(
            selected = state.loweringOtherAudio, onClick = { setLower(!state.loweringOtherAudio) },
            label = { Text("Lower other audio", Modifier.padding(vertical = 8.dp)) },
            leadingIcon = if (state.loweringOtherAudio) ({ Icon(Icons.Outlined.Check, contentDescription = null) }) else null,
        )
        Text(
            "Other audio can continue. Control Spoken Margins here; Lock Screen and headphone controls may control the other app.",
            color = MarginTheme.colors.secondaryText,
        )
        Line("Turn mix off", turnOff)
    }

enum class SleepEnd { Chapter, Item }

fun PlayerState.sleepEnd(): SleepEnd? = when {
    sleepsAtEndOfChapter -> SleepEnd.Chapter
    sleepsAtEndOfItem -> SleepEnd.Item
    else -> null
}

sealed interface SleepChoice {
    data class Minutes(val minutes: Int) : SleepChoice
    data class AtEnd(val ofChapter: Boolean) : SleepChoice
    data object Extend : SleepChoice
    data object Off : SleepChoice
}

/** [mode] is which end the timer waits for, if any. [noun] is what the listener calls the item. */
@Composable
fun SleepSheet(remainingMs: Long?, mode: SleepEnd?, noun: String, hasChapters: Boolean, preview: SleepPreview = SleepPreview(),
               pick: (SleepChoice) -> Unit) =
    SheetColumn("Sleep Timer") {
        sleepWords(remainingMs, mode, noun)?.let { Text(it, color = MarginTheme.colors.secondaryText) }
        preview.line?.let { Text(it) }
        preview.strip?.let { SleepStripView(it) }
        for (minutes in listOf(15, 30, 45, 60)) Line("$minutes minutes") { pick(SleepChoice.Minutes(minutes)) }
        if (hasChapters) Line("End of chapter") { pick(SleepChoice.AtEnd(ofChapter = true)) }
        Line("End of $noun") { pick(SleepChoice.AtEnd(ofChapter = false)) }
        if (remainingMs != null || mode != null) {
            Line("Add 15 minutes") { pick(SleepChoice.Extend) }
            Line("Turn off") { pick(SleepChoice.Off) }
        }
    }

/**
 * What will still play is an outline, what comes after the stop is solid and faint, and the moon sits over the stop, so
 * the two read apart without colour. The line above says the same in words.
 */
@Composable
private fun SleepStripView(strip: SleepStrip) {
    val colors = MarginTheme.colors
    BoxWithConstraints(Modifier.fillMaxWidth().padding(top = 4.dp).height(36.dp)) {
        val widths = stripWidths(strip.segments.map { it.seconds }, maxWidth.value, gap = 4f, minimum = 16f)
        val stop = widths.take(strip.stopIndex).sum() + strip.stopIndex * 4f +
            (widths.getOrNull(strip.stopIndex) ?: 0f) * strip.stopFraction.toFloat()
        Icon(Icons.Outlined.Bedtime, contentDescription = null, Modifier.offset(x = (stop - 10f).coerceIn(0f, maxOf(0f, maxWidth.value - 20f)).dp).size(20.dp))
        Canvas(Modifier.fillMaxWidth().height(10.dp).align(Alignment.BottomStart)) {
            var x = 0f
            val line = 1.5.dp.toPx()
            val round = CornerRadius(size.height / 2)
            strip.segments.zip(widths).forEach { (segment, width) ->
                val whole = width.dp.toPx()
                val plays = segment.playsFraction.toFloat().coerceIn(0f, 1f) * whole
                if (plays > line) drawRoundRect(colors.evergreen, Offset(x + line / 2, line / 2),
                    Size(plays - line, size.height - line), round, style = Stroke(line))
                if (whole - plays > 0f) drawRoundRect(colors.text.copy(alpha = 0.3f), Offset(x + plays, 0f),
                    Size(whole - plays, size.height), round)
                x += whole + 4.dp.toPx()
            }
        }
    }
}

/** Each stretch in proportion to its length, never under [minimum], filling [total] less a [gap] between them. */
internal fun stripWidths(seconds: List<Double>, total: Float, gap: Float, minimum: Float): List<Float> {
    if (seconds.isEmpty()) return emptyList()
    val available = maxOf(0f, total - gap * (seconds.size - 1))
    val floor = minOf(minimum, available / seconds.size)
    val pinned = mutableSetOf<Int>()
    val widths = MutableList(seconds.size) { floor }
    do {
        val free = seconds.indices.filter { it !in pinned }
        val room = available - pinned.size * floor
        val sum = free.sumOf { maxOf(0.0, seconds[it]) }
        var changed = false
        for (index in free) {
            val share = if (sum > 0) (maxOf(0.0, seconds[index]) / sum).toFloat() * room else room / free.size
            if (share < floor) {
                pinned += index
                widths[index] = floor
                changed = true
            } else widths[index] = share
        }
    } while (changed)
    return widths
}

fun sleepWords(remainingMs: Long?, mode: SleepEnd?, noun: String): String? = when {
    mode == SleepEnd.Chapter -> "Pauses at the end of the chapter"
    mode == SleepEnd.Item -> "Stops at the end of the $noun"
    remainingMs != null -> "Sleep in ${minutesLeft(remainingMs)}"
    else -> null
}

@Composable
private fun Line(words: String, onClick: () -> Unit) {
    Text(words, Modifier.fillMaxWidth().clickable(onClick = onClick).heightIn(min = 48.dp).padding(vertical = 12.dp))
}

@Composable
fun ChaptersSheet(chapters: List<MapChapter>, kind: ItemKind, textLength: Int, currentId: String?, pick: (MapChapter) -> Unit) =
    SheetColumn("Chapters") {
        if (chapters.isEmpty()) Text("No chapters yet. Listening Map can make them.")
        for (chapter in chapters) {
            val now = chapter.id == currentId
            val place = chapter.startMs?.takeIf { kind == ItemKind.Audio }?.let(::clock)
                ?: chapter.charStart?.takeIf { textLength > 0 }?.let { "${it.toLong() * 100 / textLength}%" }
            Row(
                Modifier.fillMaxWidth().clickable(onClickLabel = "Play from here") { pick(chapter) }.heightIn(min = 48.dp)
                    .padding(vertical = 8.dp).semantics { selected = now },
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(Modifier.weight(1f)) {
                    Text(chapter.title, style = MaterialTheme.typography.titleMedium)
                    chapter.summary?.let { Text(it, color = MarginTheme.colors.secondaryText) }
                    Text(listOfNotNull(place, "Playing".takeIf { now }).joinToString(" · "), style = MaterialTheme.typography.labelMedium)
                }
                if (now) Icon(Icons.Outlined.Check, contentDescription = null)
            }
        }
    }

/** The items lined up after this one. */
@Composable
fun QueueSheet(queue: List<String>, title: (String) -> String, set: (List<String>) -> Unit, playNow: (String) -> Unit) =
    SheetColumn("Play queue") {
        if (queue.isEmpty()) {
            Text("Nothing queued. Choose Play Next or Add to Queue on an episode, article or PDF, and it plays after the one you are listening to.")
        } else {
            Text("Plays in this order", color = MarginTheme.colors.secondaryText)
        }
        queue.forEachIndexed { index, id ->
            val name = title(id)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(name, Modifier.weight(1f).clickable(onClickLabel = "Play now") { playNow(id) }.heightIn(min = 48.dp).padding(vertical = 12.dp))
                IconButton({ set(queue.moved(index, index - 1)) }, enabled = index > 0) {
                    Icon(Icons.Outlined.ArrowUpward, contentDescription = "Move $name up")
                }
                IconButton({ set(queue.moved(index, index + 1)) }, enabled = index < queue.lastIndex) {
                    Icon(Icons.Outlined.ArrowDownward, contentDescription = "Move $name down")
                }
                IconButton({ set(queue - id) }) { Icon(Icons.Outlined.Close, contentDescription = "Remove $name") }
            }
        }
        if (queue.isNotEmpty()) TextButton({ set(emptyList()) }) { Text("Clear queue") }
    }

fun <T> List<T>.moved(from: Int, to: Int): List<T> =
    if (from !in indices || to !in indices) this else toMutableList().also { it.add(to, it.removeAt(from)) }

/** What the sheet asks of the Listening Map. */
interface MapActions {
    suspend fun build()
    suspend fun prompt(): String

    /** Throws [MapRejected]. */
    suspend fun paste(response: String)
    suspend fun repairPrompt(response: String, error: String): String
}

/** Build a map on the phone, or take one from the listener's own AI: copy the prompt, paste the answer back. */
@Composable
fun MapSheet(outline: ItemOutline, map: MapActions, itemId: String = "") = SheetColumn("Listening Map") {
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboard.current
    var response by rememberSaveable(itemId) { mutableStateOf("") }
    var error by rememberSaveable(itemId) { mutableStateOf<String?>(null) }
    var status by rememberSaveable(itemId) { mutableStateOf<String?>(null) }

    suspend fun copy(text: String) {
        clipboard.setClipEntry(androidx.compose.ui.platform.ClipEntry(android.content.ClipData.newPlainText("Listening Map prompt", text)))
        status = "Prompt copied. Paste it into your AI, then bring its answer back here."
    }
    fun run(work: suspend () -> Unit) {
        scope.launch {
            try {
                work()
            } catch (failure: MapRejected) {
                error = failure.message
            } catch (failure: Exception) {
                if (failure is kotlinx.coroutines.CancellationException) throw failure
                status = failure.message ?: "That didn't work."
            }
        }
    }

    outline.overview?.let { Text(it) }
    Text(
        if (outline.chapters.isEmpty()) "No chapters yet." else "${outline.chapters.size} chapters",
        color = MarginTheme.colors.secondaryText,
    )
    if (outline.canBuild) Button({ run { map.build(); status = "Chapters made on this phone." } }, Modifier.fillMaxWidth()) {
        Text("Build a map on this phone")
    }
    if (outline.canPaste) {
        OutlinedButton({ run { copy(map.prompt()) } }, Modifier.fillMaxWidth()) { Text("Copy the prompt for your AI") }
        OutlinedTextField(
            response, { response = it; error = null }, Modifier.fillMaxWidth(), label = { Text("Paste its answer") },
            minLines = 4, maxLines = 8, isError = error != null,
        )
        Button({ run { map.paste(response); response = ""; error = null; status = "Your map is in place." } },
            Modifier.fillMaxWidth(), enabled = response.isNotBlank()) { Text("Use this map") }
        error?.let { code ->
            Text("That map couldn't be used ($code).", color = MaterialTheme.colorScheme.error)
            OutlinedButton({ run { copy(map.repairPrompt(response, code)) } }, Modifier.fillMaxWidth()) { Text("Copy a repair prompt") }
        }
    } else if (!outline.canBuild && outline.chapters.isEmpty()) {
        Text("A map can't be made for this recording here. It needs its words and its length on this phone, and no chapters from the publisher.")
    }
    status?.let { Text(it) }
}
