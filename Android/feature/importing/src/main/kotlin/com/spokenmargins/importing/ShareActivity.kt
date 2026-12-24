package com.spokenmargins.importing

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.spokenmargins.contracts.ImportHost
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.design.SpokenMarginsTheme
import kotlinx.coroutines.launch

/** The share sheet and Open With: a card over the other app that adds what it was handed, as iPhone's extension does. */
class ShareActivity : ComponentActivity() {
    private val model: ImportModel by viewModels<ImportModel> {
        viewModelFactory { initializer { ImportModel(host!!.importer, inbox = ImportInbox(applicationContext)) } }
    }

    private val host get() = application as? ImportHost

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Until the app supplies its importer there is nothing to add to.
        if (host == null) return finish()
        // A rotation keeps the model, which already has what it was handed.
        if (savedInstanceState == null) receive(intent)
        setContent {
            SpokenMarginsTheme {
                val state by model.state.collectAsStateWithLifecycle()
                LaunchedEffect(state.packet) {
                    state.packet?.let {
                        model.packetOpened()
                        openApp(EXTRA_OPEN_PACKET, it)
                    }
                }
                ShareSheet(state, onClose = ::finish) {
                    ImportOutcomes(
                        state,
                        onOpen = { openApp(EXTRA_OPEN_ITEM, it.itemId) },
                        onFollow = null,
                        onChoose = model::choose,
                        onCancelReview = ::finish,
                        openLabel = "Open Spoken Margins",
                    )
                }
            }
        }
    }

    private fun receive(intent: Intent) {
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val files = sharedFiles(intent)
        lifecycleScope.launch {
            when {
                files.isNotEmpty() -> {
                    val copies = files.map { IncomingFiles.copy(applicationContext, it) }
                    model.add(copies.filterNotNull().map { Incoming(it) })
                    if (copies.any { it == null }) model.report("A file couldn't be read. Try sharing it again.")
                }
                !text.isNullOrBlank() -> {
                    // A page shared from a browser comes with its title; iPhone reads a lone link as a link.
                    val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
                    val importer = host!!.importer
                    val found = importer.classify(text)
                    if (found is com.spokenmargins.contracts.Pasted.Link) model.add(ImportRequest.Link(found.url))
                    else model.add(ImportRequest.PlainText(subject, text))
                }
                else -> model.report("There was nothing to add.")
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun sharedFiles(intent: Intent): List<Uri> = when (intent.action) {
        Intent.ACTION_VIEW -> listOfNotNull(intent.data)
        Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra(Intent.EXTRA_STREAM))
        Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        else -> emptyList()
    }

    private fun openApp(extra: String, value: String) {
        val launch = packageManager.getLaunchIntentForPackage(packageName) ?: return
        startActivity(launch.putExtra(extra, value).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP))
        finish()
    }

    companion object {
        /** What the app's main screen should open, as an extra on its launch intent. */
        const val EXTRA_OPEN_ITEM = "com.spokenmargins.openItem"
        const val EXTRA_OPEN_PACKET = "com.spokenmargins.openPacket"
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ShareSheet(state: ImportState, onClose: () -> Unit, outcomes: @Composable () -> Unit) {
    ModalBottomSheet(onDismissRequest = onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        ShareContent(state, onClose, outcomes)
    }
}

@Composable
fun ShareContent(state: ImportState, onClose: () -> Unit, outcomes: @Composable () -> Unit) {
    Column(
        Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Spoken Margins", style = MaterialTheme.typography.titleLarge)
        outcomes()
        // Closing while it works would stop the import, so the button says so.
        TextButton(onClose, Modifier.heightIn(min = 48.dp)) { Text(if (state.working == null) "Done" else "Cancel") }
    }
}
