package com.spokenmargins.margins

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import com.spokenmargins.contracts.EndPhraseHint
import androidx.compose.material3.IconButton
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.Alignment
import androidx.compose.material.icons.outlined.GraphicEq
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.filled.FiberManualRecord
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.design.MarginTheme
import com.spokenmargins.design.clock

private const val MICROPHONE_PRIMER =
    "To record your Margin, Spoken Margins needs the microphone. Recordings stay on your phone unless you choose to share them."

/** Speaks or writes a Margin at the listener's place, or in answer to [replyToId]. */
@Composable
fun CaptureScreen(services: Services, navigator: Navigator, written: Boolean, replyToId: String?) {
    val context = LocalContext.current
    val model = viewModel(key = "capture-$written-$replyToId") {
        val week = PreferencesListenBackStore(context.applicationContext)
        CaptureModel(services, written, replyToId, PreferencesDraftStore(context.applicationContext),
            episodeMargin = { week.load().let { it.episode.getOrNull(it.position) } })
    }
    CaptureContent(services, navigator, model)
}

@Composable
internal fun CaptureContent(services: Services, navigator: Navigator, model: CaptureModel) {
    val context = LocalContext.current
    val state by model.state.collectAsState()
    val recorder by services.recorder.state.collectAsState()
    var confirm by remember { mutableStateOf<Confirm?>(null) }
    fun granted() = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { model.microphone(it, asked = true) }

    LaunchedEffect(state.phase) {
        if (state.phase == CapturePhase.Primer && granted()) model.microphone(true, asked = false)
    }
    LaunchedEffect(state.done) { if (state.done) navigator.back() }
    // The screen stays on while the listener is talking.
    val window = LocalActivity.current?.window
    DisposableEffect(state.phase == CapturePhase.Recording) {
        if (state.phase == CapturePhase.Recording) window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        onDispose { window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }
    }
    fun leave() {
        if (model.hasSomethingToLose()) confirm = Confirm.Discard else if (state.phase == CapturePhase.NothingPlaying) navigator.back()
        else model.cancel()
    }
    BackHandler(enabled = !state.done) { leave() }

    val writing = state.writing
    val dark = !writing
    val accent = if (dark) MarginTheme.colors.listeningAccent else MarginTheme.colors.evergreen
    Surface(Modifier.fillMaxSize(), color = if (dark) MarginTheme.colors.listeningBackground else MarginTheme.colors.bone,
        contentColor = if (dark) Color.White else MarginTheme.colors.text) {
        Column(Modifier.imePadding()) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                val (status, icon) = when (state.phase) {
                    CapturePhase.Preparing -> "Finding your place" to Icons.Outlined.Mic
                    CapturePhase.NothingPlaying -> "Nothing is playing" to Icons.Outlined.Mic
                    CapturePhase.Primer, CapturePhase.Denied -> "Microphone needed" to Icons.Outlined.Mic
                    CapturePhase.Starting -> "Starting microphone" to Icons.Outlined.Mic
                    CapturePhase.Recording -> "Recording Margin" to Icons.Filled.FiberManualRecord
                    CapturePhase.NotCapturing -> "Microphone isn't recording" to Icons.Outlined.Warning
                    CapturePhase.Writing -> "Write a Margin" to Icons.Outlined.EditNote
                    CapturePhase.Saving -> "Saving Margin…" to Icons.Outlined.Check
                    CapturePhase.NotSaved -> "No Margin was saved" to Icons.Outlined.Warning
                }
                Row(Modifier.semantics(mergeDescendants = true) { heading(); liveRegion = LiveRegionMode.Polite },
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(icon, null, tint = accent)
                    Text(status, style = MaterialTheme.typography.titleMedium, color = accent)
                }
                state.answering?.let {
                    val whose = if (it.isFriends) friendName(it.senderName) else "your Margin"
                    val switchable = state.phase != CapturePhase.Saving
                    // The words say which it is; nothing rests on colour.
                    if (state.notAReply) Column {
                        Text("Not a reply")
                        TextButton(onClick = model::switchReply, Modifier.touchTarget, enabled = switchable) {
                            Text("Reply to $whose", color = accent)
                        }
                    } else Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Replying to $whose: “${words(it).take(90)}”", Modifier.weight(1f))
                        IconButton(onClick = model::switchReply, enabled = switchable) {
                            Icon(Icons.Outlined.Close, "Stop replying", tint = accent)
                        }
                    }
                }
                when (state.phase) {
                    CapturePhase.NotSaved -> Text("Anything you said is kept, and tried again the next time you open the app.")
                    CapturePhase.NothingPlaying -> Text("Start listening to something, then add a Margin at that place.")
                    CapturePhase.Primer -> Text(MICROPHONE_PRIMER, style = MaterialTheme.typography.titleMedium)
                    CapturePhase.Denied -> Text("The microphone is off for Spoken Margins. You can turn it on in Settings, or write this Margin instead.")
                    CapturePhase.Recording -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        val elapsed = clock(recorder.elapsedMs)
                        Text(elapsed, Modifier.semantics { contentDescription = "Recording duration $elapsed" },
                            style = MaterialTheme.typography.displayLarge)
                        LinearProgressIndicator(progress = { recorder.level.coerceIn(0f, 1f) }, Modifier.fillMaxWidth(), color = accent,
                            drawStopIndicator = {})
                    }
                    CapturePhase.NotCapturing -> Text(
                        if (recorder.elapsedMs > 0) "The microphone stopped. What you said so far is kept if you tap Save."
                        else "Nothing is being recorded right now.")
                    else -> Unit
                }
                if (state.title.isNotEmpty()) {
                    Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(
                        containerColor = MarginTheme.colors.captureBackground, contentColor = MarginTheme.colors.captureText)) {
                        Column(Modifier.padding(16.dp).semantics(mergeDescendants = true) {}) {
                            Text("Saved listening position", style = MaterialTheme.typography.labelMedium)
                            Text(state.title, style = MaterialTheme.typography.titleMedium)
                            Text(placeWords(state.place))
                            state.place.quote?.takeIf { it.isNotBlank() }?.let { Text("“$it”") }
                        }
                    }
                }
                if (writing) {
                    val focus = remember { FocusRequester() }
                    LaunchedEffect(Unit) { focus.requestFocus() }
                    val to = state.answering?.takeIf { it.isFriends && !state.notAReply }?.let { friendName(it.senderName) }
                    OutlinedTextField(state.draft, model::edit, Modifier.fillMaxWidth().focusRequester(focus), minLines = 5,
                        enabled = state.phase == CapturePhase.Writing,
                        label = { Text(if (to != null && to != "A friend") "What do you want to say to $to?" else "Your Margin") })
                }
                state.error?.let {
                    Row(Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Assertive },
                        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(Icons.Outlined.Warning, "Problem")
                        Text(it)
                    }
                }
            }
            // Buttons keep their places while the states above change (#6478).
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val primary = if (dark) ButtonDefaults.buttonColors(
                    containerColor = MarginTheme.colors.captureBackground, contentColor = MarginTheme.colors.captureText,
                    disabledContainerColor = MarginTheme.colors.captureBackground.copy(alpha = 0.5f),
                    disabledContentColor = MarginTheme.colors.captureText) else ButtonDefaults.buttonColors()
                val saveWords = if (state.resumes) "Save & resume" else "Save Margin"
                if (state.phase in setOf(CapturePhase.Primer, CapturePhase.Denied, CapturePhase.Starting, CapturePhase.Recording, CapturePhase.NotCapturing)) {
                    TextButton(onClick = { if (model.hasSomethingToLose()) confirm = Confirm.Write else model.writeInstead() },
                        Modifier.touchTarget) {
                        Icon(Icons.Outlined.EditNote, null, Modifier.padding(end = 8.dp), tint = accent)
                        Text("Write instead", color = accent)
                    }
                }
                if (state.phase == CapturePhase.NotCapturing) {
                    TextButton(onClick = model::retry, Modifier.touchTarget) { Text("Try again", color = accent) }
                }
                // The spoken way to finish, just above Save (#5729). Its room is kept from the first frame, so no button moves
                // when listening starts or stops (#6478).
                if (!writing && state.phase !in setOf(CapturePhase.Primer, CapturePhase.Denied, CapturePhase.NothingPlaying)) {
                    val finishing = state.endPhrase == EndPhraseHint.Finishing
                    val shown = state.phase == CapturePhase.Recording && state.endPhrase != EndPhraseHint.None
                    Row(Modifier.align(Alignment.End).alpha(if (shown) 1f else 0f).then(
                        if (shown) Modifier.semantics(mergeDescendants = true) {
                            contentDescription = if (finishing) "Heard stop margin. Finishing" else "Say stop margin to finish"
                        } else Modifier.clearAndSetSemantics {}), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Icon(if (finishing) Icons.Outlined.Check else Icons.Outlined.GraphicEq, null, tint = accent)
                        Text("“stop margin”", color = accent)
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    TextButton(onClick = { leave() }, Modifier.touchTarget, enabled = state.phase != CapturePhase.Saving) {
                        Icon(Icons.Outlined.Close, null, Modifier.padding(end = 8.dp), tint = accent)
                        Text(if (state.phase in setOf(CapturePhase.NothingPlaying, CapturePhase.NotSaved)) "Close" else "Cancel", color = accent)
                    }
                    val button = Modifier.weight(1f).touchTarget
                    when (state.phase) {
                        CapturePhase.Primer -> Button(onClick = { ask.launch(Manifest.permission.RECORD_AUDIO) }, button, colors = primary) {
                            Text("Continue")
                        }
                        CapturePhase.Denied -> Button(onClick = {
                            context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
                        }, button, colors = primary) { Text("Open Settings") }
                        CapturePhase.Recording, CapturePhase.NotCapturing ->
                            Button(onClick = model::saveRecording, button, colors = primary,
                                enabled = state.phase == CapturePhase.Recording || recorder.elapsedMs > 0 || state.error != null) {
                                Text(saveWords)
                            }
                        CapturePhase.Writing -> Button(onClick = model::saveWritten, button, colors = primary, enabled = state.draft.isNotBlank()) {
                            Text(saveWords)
                        }
                        CapturePhase.Saving -> Button(onClick = {}, button, colors = primary, enabled = false) { Text("Saving Margin…") }
                        else -> Unit
                    }
                }
            }
        }
    }

    confirm?.let { which ->
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text(if (which == Confirm.Write) "Write this Margin instead?" else if (writing) "Discard this Margin?" else "Discard this recording?") },
            text = {
                Text(when {
                    which == Confirm.Write -> "The recording has not been saved. Writing starts at the same listening position, without it."
                    writing -> "Your words have not been saved."
                    else -> "This Margin has not been saved. Discarding returns to your listening position."
                })
            },
            confirmButton = {
                TextButton(onClick = {
                    confirm = null
                    if (which == Confirm.Write) model.writeInstead() else model.cancel()
                }) { Text(if (which == Confirm.Write) "Discard recording and write" else "Discard") }
            },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text(if (writing) "Keep writing" else "Keep recording") } },
        )
    }
}

private enum class Confirm { Discard, Write }
