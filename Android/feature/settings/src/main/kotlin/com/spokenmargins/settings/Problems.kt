package com.spokenmargins.settings

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** Runs [work]. The core and the disk can refuse, and an uncaught refusal would close the app. */
internal fun CoroutineScope.attempt(failed: (String) -> Unit, work: suspend () -> Unit) = launch {
    try {
        work()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        failed(e.message.orEmpty())
    }
}

/** Said over the page, so no control moves to make room. */
@Composable
internal fun Problem(text: String, onDismiss: () -> Unit) = AlertDialog(
    onDismissRequest = onDismiss,
    text = { Text(text) },
    confirmButton = { TextButton(onDismiss) { Text("OK") } },
)
