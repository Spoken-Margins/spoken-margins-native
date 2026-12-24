package com.spokenmargins.library

import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import com.spokenmargins.contracts.Services
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** What the Library and an item's page do to items. A failure is said, never swallowed. */
internal class Actions(private val services: Services, private val scope: CoroutineScope, private val snackbar: SnackbarHostState) {
    fun run(block: suspend () -> Unit) {
        scope.launch {
            try {
                block()
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (failure: Exception) {
                say(failure.message ?: "That didn't work. Nothing was changed.")
            }
        }
    }

    private suspend fun say(message: String) {
        snackbar.currentSnackbarData?.dismiss()
        snackbar.showSnackbar(message, duration = SnackbarDuration.Short)
    }

    private suspend fun offerUndo(message: String, undo: suspend () -> Unit) {
        snackbar.currentSnackbarData?.dismiss()
        if (snackbar.showSnackbar(message, "Undo", duration = SnackbarDuration.Long) == SnackbarResult.ActionPerformed) run(undo)
    }

    fun setFinished(ids: List<String>, finished: Boolean) = run {
        ids.forEach { services.library.setFinished(it, finished) }
        val what = if (ids.size == 1) "Marked" else "${ids.size} items marked"
        offerUndo("$what ${if (finished) "finished" else "unfinished"}") { ids.forEach { services.library.setFinished(it, !finished) } }
    }

    fun trash(ids: List<String>) = run {
        services.library.moveToTrash(ids)
        val what = if (ids.size == 1) "Moved" else "${ids.size} items moved"
        offerUndo("$what to Recently Deleted") { services.library.restore(ids) }
    }

    fun queueAppend(ids: List<String>) = run {
        val queue = services.player.state.value.queue
        services.player.setQueue(queue + ids.filterNot { it in queue })
        say("Added to the queue")
    }

    fun queueRemove(ids: List<String>) = run {
        services.player.setQueue(services.player.state.value.queue.filterNot { it in ids })
        say("Removed from the queue")
    }

    fun playNext(id: String) = run {
        services.player.setQueue(listOf(id) + services.player.state.value.queue.filterNot { it == id })
        say("Plays next")
    }

    /** Play, or pause when this item is the one sounding. */
    fun togglePlay(id: String) = run {
        val state = services.player.state.value
        when {
            state.itemId != id -> services.player.play(id)
            state.playing -> services.player.pause()
            else -> services.player.resume()
        }
    }

    fun download(id: String) = run { services.library.download(id) }
    fun removeDownload(id: String) = run { services.library.removeDownload(id) }

    fun setAssignment(collectionId: String, itemId: String?) = run { services.library.setAssignment(collectionId, itemId) }

    fun playNow(id: String) = run {
        services.player.setQueue(services.player.state.value.queue.filterNot { it == id })
        services.player.play(id)
    }

    fun setQueue(ids: List<String>) = run { services.player.setQueue(ids) }

    fun saveCollection(id: String?, name: String, itemIds: List<String>) = run { services.library.saveCollection(id, name, itemIds) }
}
