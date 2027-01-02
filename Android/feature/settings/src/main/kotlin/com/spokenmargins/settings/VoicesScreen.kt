package com.spokenmargins.settings

import android.content.Context
import android.net.ConnectivityManager
import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SettingsRules
import com.spokenmargins.contracts.Voice
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

private fun about(engine: Voice.Engine) = when (engine) {
    Voice.Engine.Kitten -> "KittenML · Apache-2.0"
    Voice.Engine.Supertonic -> "Supertone · Open RAIL-M, with use restrictions"
    Voice.Engine.Kokoro -> "hexgrad · Apache-2.0"
    Voice.Engine.System -> "Your phone’s own voice"
}

private fun isMetered(context: Context) = context.getSystemService(ConnectivityManager::class.java)?.isActiveNetworkMetered == true

/** Every voice, with a sample to hear, its size and licence, and Download or Remove. */
@Composable
fun VoicesScreen(services: Services, navigator: Navigator) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val voices by services.narration.voices.collectAsStateWithLifecycle()
    val selected by services.narration.selected.collectAsStateWithLifecycle()
    val settings by services.settings.settings.collectAsStateWithLifecycle(AppSettings())
    val rules by produceState<SettingsRules?>(null) { value = runCatching { services.settings.rules() }.getOrNull() }
    var asking by remember { mutableStateOf<Voice?>(null) }
    var afterTerms by remember { mutableStateOf<(() -> Unit)?>(null) }
    var removing by remember { mutableStateOf<Voice?>(null) }
    var sampling by remember { mutableStateOf<Pair<String, Job>?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    /** What the voices answered to the last thing asked of one: its id, and their words. Gone with the page. */
    var said by remember { mutableStateOf<Pair<String, String>?>(null) }

    /** James and Lily's model has use restrictions, so it waits for the Terms. */
    fun agreed(voice: Voice, then: () -> Unit) {
        // Rules that haven't loaded agree to nothing.
        val accepted = rules?.let { it.termsVersion == settings.termsAcceptedVersion } == true
        if (voice.engine != Voice.Engine.Supertonic || accepted) then()
        else afterTerms = then
    }

    fun attempt(failed: String, work: suspend () -> Unit) {
        problem = null
        scope.launch { runCatching { work() }.onFailure { if (it is kotlinx.coroutines.CancellationException) throw it; problem = failed } }
    }

    /** A refused download, or another voice standing in for a sample, is said under the voice that was asked for. */
    fun answered(voice: Voice) {
        said = services.narration.notice.value?.let { voice.id to it }
    }

    fun fetch(voice: Voice) {
        said = null
        attempt("Couldn't download ${voice.name}. Check your connection and try again.") {
            services.narration.download(voice.id)
            answered(voice)
        }
    }

    fun sample(voice: Voice) {
        val playing = sampling
        playing?.second?.cancel()
        sampling = null
        if (playing?.first == voice.id) return
        said = null
        agreed(voice) {
            services.player.pause()
            val job = scope.launch {
                runCatching { playSample(services.narration, voice.id) { answered(voice) } }
                    .onFailure { if (it !is kotlinx.coroutines.CancellationException) problem = "Couldn't play ${voice.name}." }
                if (sampling?.first == voice.id) sampling = null
            }
            sampling = voice.id to job
        }
    }

    fun download(voice: Voice) = agreed(voice) {
        val large = voice.downloadBytes > (rules?.askBeforeMeteredDownloadBytes ?: 0)
        if (large && isMetered(context)) asking = voice
        else fetch(voice)
    }

    val pending = afterTerms
    if (pending != null) {
        BackHandler { afterTerms = null }
        TermsPage(
            settings, rules, change = { edit -> attempt("Couldn't save that you agreed. Try again.") { services.settings.update(edit) } }, back = { afterTerms = null },
            decline = "Keep my current voice",
            onAnswered = { afterTerms = null; pending() },
        )
        return
    }

    Page("Voices", onBack = navigator::back) {
        problem?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        Group(note = "Downloaded voices run on this phone. Spoken text never leaves it.") {
            if (voices.isEmpty()) Note("No voices are listed yet. Check your connection and open this screen again.", Modifier.padding(16.dp))
            voices.forEachIndexed { index, voice ->
                if (index > 0) Divide()
                val ready = voice.state == Voice.State.Ready
                val chosen = voice.id == selected?.id
                Column(Modifier.fillMaxWidth().padding(bottom = 8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Row(
                            Modifier.weight(1f).selectable(chosen, enabled = ready, role = Role.RadioButton) {
                                agreed(voice) { attempt("Couldn't switch to ${voice.name}.") { services.narration.select(voice.id) } }
                            }.heightIn(min = 64.dp).padding(start = 16.dp, top = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(chosen, onClick = null, enabled = ready)
                            Column(Modifier.weight(1f).padding(start = 12.dp, end = 8.dp)) {
                                Text(voice.name, style = MaterialTheme.typography.titleMedium)
                                Note(about(voice.engine))
                                val size = if (voice.downloadBytes > 0) Formatter.formatShortFileSize(context, voice.downloadBytes) else null
                                when (voice.state) {
                                    Voice.State.Ready -> Note(if (chosen) "Reading to you" else "Ready")
                                    Voice.State.NotDownloaded -> Note(size?.let { "$it to download" } ?: "Not downloaded")
                                    Voice.State.Downloading -> Note("Downloading ${((voice.progress ?: 0f) * 100).toInt()}%")
                                    Voice.State.Failed -> Note("The download didn’t finish")
                                    Voice.State.Unavailable ->
                                        Note("No offline voice on this phone. Add one in the phone’s speech settings, then close Spoken Margins and open it again.")
                                }
                            }
                        }
                        if (ready) IconButton({ sample(voice) }) {
                            val playing = sampling?.first == voice.id
                            Icon(
                                if (playing) Icons.Outlined.Stop else Icons.Outlined.PlayArrow,
                                contentDescription = if (playing) "Stop the ${voice.name} sample" else "Hear a sample of ${voice.name}",
                            )
                        }
                    }
                    if (voice.state == Voice.State.Downloading) LinearProgressIndicator(
                        progress = { voice.progress ?: 0f },
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).semantics { contentDescription = "Downloading ${voice.name}" },
                    )
                    said?.takeIf { it.first == voice.id }?.let { Note(it.second, Modifier.padding(horizontal = 16.dp)) }
                    val buttons = Modifier.padding(start = 40.dp)
                    when (voice.state) {
                        Voice.State.NotDownloaded -> TextButton({ download(voice) }, buttons) { Text("Download ${voice.name}") }
                        Voice.State.Failed -> TextButton({ download(voice) }, buttons) { Text("Try ${voice.name} again") }
                        Voice.State.Ready ->
                            if (voice.downloadBytes > 0 && !chosen) TextButton({ removing = voice }, buttons) { Text("Remove ${voice.name}") }
                        Voice.State.Downloading, Voice.State.Unavailable -> {}
                    }
                }
            }
        }
    }

    asking?.let { voice ->
        Confirm(
            "Download ${voice.name} without Wi-Fi?",
            "It is ${Formatter.formatShortFileSize(context, voice.downloadBytes)}. On mobile data that can use a lot of your plan.",
            "Download", onDismiss = { asking = null },
        ) { fetch(voice) }
    }
    removing?.let { voice ->
        Confirm("Remove ${voice.name}?", "Its files are deleted. You can download it again here.", "Remove", onDismiss = { removing = null }) {
            attempt("Couldn't remove ${voice.name}.") { services.narration.remove(voice.id) }
        }
    }
}
