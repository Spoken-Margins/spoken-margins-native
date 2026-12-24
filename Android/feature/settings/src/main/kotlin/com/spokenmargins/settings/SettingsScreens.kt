package com.spokenmargins.settings

import android.content.Context
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.FileUpload
import androidx.compose.material.icons.outlined.Headphones
import androidx.compose.material.icons.outlined.HelpOutline
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.NoteAdd
import androidx.compose.material.icons.outlined.PanTool
import androidx.compose.material.icons.outlined.People
import androidx.compose.material.icons.outlined.Storage
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.DoublePress
import com.spokenmargins.contracts.FootnoteMode
import com.spokenmargins.contracts.Navigator
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.SettingsRules
import kotlinx.coroutines.launch
import java.io.File

class SettingsFileProvider : FileProvider()

/** The pages under the Settings tab. A path, so back goes up one level. */
internal object Pages {
    const val ROOT = ""
    const val NOTES = "notes"
    const val LISTENING = "listening"
    const val STORAGE = "storage"
    const val PRIVACY = "privacy"
    const val HELP = "help"
    const val ABOUT = "about"
    const val TERMS = "about/terms"
    const val LICENCES = "about/licences"
}

/** The speeds the player keeps, iPhone's quarter steps. Any other number is rounded to one of these. */
internal val SpeedChoices = listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f)

internal fun speedLabel(speed: Float) = "${if (speed == speed.toInt().toFloat()) speed.toInt().toString() else speed.toString()}×"

@Composable
fun SettingsScreen(services: Services, navigator: Navigator) = SettingsScreen(services, navigator, Pages.ROOT)

@Composable
internal fun SettingsScreen(services: Services, navigator: Navigator, start: String) {
    var page by rememberSaveable { mutableStateOf(start) }
    val up = { page = page.substringBeforeLast('/', Pages.ROOT) }
    BackHandler(enabled = page != Pages.ROOT, onBack = up)

    val settings by services.settings.settings.collectAsStateWithLifecycle(AppSettings())
    val rules by produceState<SettingsRules?>(null) { value = runCatching { services.settings.rules() }.getOrNull() }
    val scope = rememberCoroutineScope()
    var problem by remember { mutableStateOf<String?>(null) }
    val change: ((AppSettings) -> AppSettings) -> Unit = { edit ->
        problem = null
        scope.attempt({ problem = "That setting couldn’t be saved. ${it}" }) { services.settings.update(edit) }
    }

    when {
        page == Pages.NOTES -> NotesPage(navigator, up)
        page == Pages.LISTENING -> ListeningPage(services, navigator, settings, rules, change, up)
        page == Pages.STORAGE -> StoragePage(services, settings, rules, change, up)
        page == Pages.PRIVACY -> PrivacyPage(settings, change, up)
        page == Pages.HELP -> HelpPage(services, rules, up)
        page == Pages.ABOUT -> AboutPage(settings, rules, { page = it }, up)
        page == Pages.TERMS -> TermsPage(settings, rules, change, up)
        page == Pages.LICENCES -> LicencesPage({ page = "${Pages.LICENCES}/$it" }, up)
        page.startsWith("${Pages.LICENCES}/") -> LicencePage(page.substringAfterLast('/'), up)
        else -> RootPage(services, navigator, settings) { page = it }
    }
    problem?.let { Problem(it) { problem = null } }
}

@Composable
private fun RootPage(services: Services, navigator: Navigator, settings: AppSettings, open: (String) -> Unit) {
    val voice by services.narration.selected.collectAsStateWithLifecycle()
    Page("Settings", onBack = null) {
        Group {
            ActionRow("Notes & Files", "Where files come in and Margins go out", Icons.Outlined.Description) { open(Pages.NOTES) }
        }
        Group {
            ActionRow("Listening", icon = Icons.Outlined.Headphones, value = voice?.name) { open(Pages.LISTENING) }
            Divide()
            ActionRow("Storage", icon = Icons.Outlined.Storage, value = "${settings.storageLimitGB} GB") { open(Pages.STORAGE) }
        }
        Group {
            ActionRow("Friends & Sharing", icon = Icons.Outlined.People) { navigator.openSharingSettings() }
            Divide()
            ActionRow("Privacy", icon = Icons.Outlined.PanTool) { open(Pages.PRIVACY) }
            Divide()
            ActionRow("Help & Diagnostics", icon = Icons.Outlined.HelpOutline) { open(Pages.HELP) }
            Divide()
            ActionRow("About", icon = Icons.Outlined.Info, value = versionOf(LocalContext.current)) { open(Pages.ABOUT) }
        }
    }
}

@Composable
private fun NotesPage(navigator: Navigator, back: () -> Unit) = Page("Notes & Files", back) {
    Group("Out", note = "Your Margins stay in the app until you send them somewhere.") {
        ActionRow("Export Margins", "Markdown or JSON, to any app", Icons.Outlined.FileUpload) { navigator.openExport() }
    }
    Group("In", note = "You can also share a page, a PDF or a document to Spoken Margins from another app.") {
        ActionRow("Add from a link or file", icon = Icons.Outlined.NoteAdd) { navigator.openAdd() }
    }
}

@Composable
private fun ListeningPage(
    services: Services, navigator: Navigator, settings: AppSettings, rules: SettingsRules?,
    change: ((AppSettings) -> AppSettings) -> Unit, back: () -> Unit,
) = Page("Listening", back) {
    val footnotes by services.narration.footnoteMode.collectAsStateWithLifecycle()
    val voice by services.narration.selected.collectAsStateWithLifecycle()
    // What the player is doing, which Now Playing can have changed since the default was chosen.
    val player by services.player.state.collectAsStateWithLifecycle()
    Group("Voice", note = "Voices run on this phone. The text you listen to never leaves it to be spoken.") {
        ActionRow("Voice", value = voice?.name ?: "Choose a voice") { navigator.openVoices() }
        Divide()
        ChoiceRow("Speaking speed", SpeedChoices.map { it to speedLabel(it) }, player.speed) { speed ->
            change { it.copy(defaultSpeed = speed) }
            services.player.setSpeed(speed)
        }
    }
    Group("Controls") {
        ChoiceRow(
            "Skip in text by", listOf("sentence" to "Sentence", "paragraph" to "Paragraph", "section" to "Section"), settings.skipUnit,
        ) { unit -> change { it.copy(skipUnit = unit) } }
        Divide()
        val seconds = rules?.skipSeconds.orEmpty().map { it to "$it seconds" }
        ChoiceRow("Podcast skip back", seconds, settings.skipBackSeconds) { value -> change { it.copy(skipBackSeconds = value) } }
        Divide()
        ChoiceRow("Podcast skip forward", seconds, settings.skipForwardSeconds) { value -> change { it.copy(skipForwardSeconds = value) } }
        Divide()
        ChoiceRow(
            "Footnotes", rules?.footnoteModes.orEmpty().map { it.id to it.title }, footnotes.stored, detail = rules?.footnoteCaption,
        ) { chosen -> FootnoteMode.entries.firstOrNull { it.stored == chosen }?.let(services.narration::setFootnoteMode) }
        Divide()
        SwitchRow("Play alongside other audio", settings.mixWithOtherAudio, "Lets music or other audio keep playing.") { on ->
            change { it.copy(mixWithOtherAudio = on) }
        }
    }
    Group("Margins") {
        ChoiceRow(
            "Headphone double-press",
            listOf(DoublePress.SkipForward to "Skip forward", DoublePress.AddMargin to "Add a Margin", DoublePress.MarkPlace to "Mark this place"),
            settings.doublePress, detail = "Not every headset reports a press.",
        ) { press -> change { it.with(press) } }
        Divide()
        SwitchRow(
            "End a Margin by saying “stop margin”", settings.endMarginByPhrase,
            "Or “end margin”. It’s heard on this phone only. Silence never ends a Margin.",
        ) { on -> change { it.copy(endMarginByPhrase = on) } }
        Divide()
        SwitchRow("Write out spoken Margins", settings.transcribeMargins, "Transcribed on this phone.") { on ->
            change { it.copy(transcribeMargins = on) }
        }
    }
    Group("Downloads") {
        SwitchRow("Download on Wi-Fi only", settings.downloadOnWifiOnly) { on -> change { it.copy(downloadOnWifiOnly = on) } }
    }
}

internal object Links {
    const val PRIVACY = "https://spokenmargins.proximitytoprogress.com/privacy/"
    const val CONTENT_POLICY = "https://spokenmargins.proximitytoprogress.com/content-policy/"
    const val COPYRIGHT = "https://spokenmargins.proximitytoprogress.com/copyright/"
    const val SUPPORT = "https://spokenmargins.proximitytoprogress.com/support/"
}

@Composable
private fun PrivacyPage(settings: AppSettings, change: ((AppSettings) -> AppSettings) -> Unit, back: () -> Unit) = Page("Privacy", back) {
    val uris = LocalUriHandler.current
    Group("Sharing", note = "Your friends see this name on the Margins you send them.") {
        var name by rememberSaveable { mutableStateOf<String?>(null) }
        LaunchedEffect(settings.displayName) { if (name == null) name = settings.displayName }
        OutlinedTextField(
            value = name.orEmpty(),
            onValueChange = { typed -> name = typed; change { it.copy(displayName = typed) } },
            label = { Text("Your name") }, singleLine = true,
            modifier = Modifier.fillMaxWidth().padding(16.dp),
        )
    }
    Group {
        ActionRow("Privacy policy") { uris.openUri(Links.PRIVACY) }
        Divide()
        ActionRow("Content policy") { uris.openUri(Links.CONTENT_POLICY) }
        Divide()
        ActionRow("Copyright and DMCA") { uris.openUri(Links.COPYRIGHT) }
    }
}

internal fun versionOf(context: Context): String {
    val info = context.packageManager.getPackageInfo(context.packageName, 0)
    return info.versionName.orEmpty().ifEmpty { "development" }
}

/** Hands a file Settings made to the share sheet. */
internal fun shareFile(context: Context, path: String, type: String) {
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.settings.files", File(path))
    val send = Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, null))
}
