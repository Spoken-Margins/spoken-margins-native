package com.spokenmargins.settings

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import com.spokenmargins.contracts.AppSettings
import com.spokenmargins.contracts.SettingsRules
import java.text.DateFormat
import java.util.Date

internal const val TERMS_FILE = "SPOKEN_MARGINS_TERMS_ANDROID.txt"

internal data class Licence(val file: String, val title: String, val detail: String)

internal val Licences = listOf(
    Licence("ANDROID_NOTICES.txt", "Libraries in this app", "What the Android app is built with"),
    Licence("SHERPA_ONNX_APACHE-2.0.txt", "Apache License 2.0", "The full text"),
    Licence("SUPERTONIC_MODEL_OPENRAIL-M.txt", "James and Lily voice model", "BigScience Open RAIL-M, with use restrictions"),
    Licence("SUPERTONIC_CODE_MIT.txt", "Supertonic code", "MIT"),
    Licence("KITTEN_NOTICES.txt", "Kitten voice", "Apache-2.0"),
    Licence("CMUdict-LICENSE.txt", "CMU Pronouncing Dictionary", "BSD-style"),
    Licence("ONNXRUNTIME_MIT.txt", "ONNX Runtime", "MIT"),
    Licence("ONNXRUNTIME_THIRD_PARTY_NOTICES.txt", "ONNX Runtime third parties", "Notices"),
    Licence("ZIPFoundation-LICENSE.txt", "ZIPFoundation", "MIT"),
    Licence("SAMPLE_PAPER_LICENSE.txt", "Sample paper", "CC BY 4.0"),
)

internal fun assetText(context: Context, name: String): String? =
    runCatching { context.assets.open(name).bufferedReader().use { it.readText() } }.getOrNull()

internal fun termsStatus(settings: AppSettings, rules: SettingsRules?): String {
    val at = settings.termsAcceptedAtMs
    return if (rules != null && settings.termsAcceptedVersion == rules.termsVersion && at != null) {
        "Agreed to version ${rules.termsVersion} on ${DateFormat.getDateInstance().format(Date(at))}"
    } else "Not agreed yet"
}

/** A screen reader moves through long text a paragraph at a time, and jumps between its numbered headings. */
@Composable
private fun Paragraphs(text: String, style: TextStyle = MaterialTheme.typography.bodyLarge) {
    val paragraphs = remember(text) { text.split(Regex("\\n\\s*\\n")).map { it.trim('\n', '\r') }.filter { it.isNotEmpty() } }
    for (paragraph in paragraphs) Text(
        paragraph, style = style,
        modifier = if (Heading.matches(paragraph)) Modifier.semantics { heading() } else Modifier,
    )
}

private val Heading = Regex("""\d{1,2}\. [^\n.]{1,60}""")

@Composable
internal fun AboutPage(settings: AppSettings, rules: SettingsRules?, open: (String) -> Unit, back: () -> Unit) = Page("About", back) {
    Group(note = "Spoken Margins reads, plays and records on this phone. There is no AI provider or API key to set up.") {
        ActionRow("Terms of Use", value = termsStatus(settings, rules)) { open(Pages.TERMS) }
        Divide()
        ActionRow("Open-source licences") { open(Pages.LICENCES) }
        Divide()
        ValueRow("Version", versionOf(LocalContext.current))
    }
}

/** The complete Terms. Agreeing records the version and the day, on this phone only. */
@Composable
internal fun TermsPage(
    settings: AppSettings, rules: SettingsRules?, change: ((AppSettings) -> AppSettings) -> Unit, back: () -> Unit,
    decline: String? = null, onAnswered: () -> Unit = back,
) = Page("Terms of Use", back) {
    val context = LocalContext.current
    val text = remember { assetText(context, TERMS_FILE) }
    if (text == null) Text("The Terms are missing from this build, so James and Lily can't be turned on.") else Paragraphs(text)
    if (rules != null && settings.termsAcceptedVersion != rules.termsVersion && text != null) {
        Button(
            onClick = {
                change { it.copy(termsAcceptedVersion = rules.termsVersion, termsAcceptedAtMs = System.currentTimeMillis()) }
                onAnswered()
            },
            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
        ) { Text("Agree and Enable On-Device Voice") }
        if (decline != null) OutlinedButton(back, Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text(decline) }
    }
}

@Composable
internal fun LicencesPage(open: (String) -> Unit, back: () -> Unit) = Page("Open-source licences", back) {
    Group {
        Licences.forEachIndexed { index, licence ->
            if (index > 0) Divide()
            ActionRow(licence.title, detail = licence.detail) { open(licence.file) }
        }
    }
}

@Composable
internal fun LicencePage(file: String, back: () -> Unit) {
    val context = LocalContext.current
    Page(Licences.find { it.file == file }?.title ?: "Licence", back) {
        val text = remember(file) { assetText(context, file) }
        SelectionContainer {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Paragraphs(text ?: "This notice is missing from the build.", MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace))
            }
        }
    }
}
