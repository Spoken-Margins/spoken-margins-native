package com.spokenmargins.data.library

import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import java.io.IOException

/** How the phone is connected, in the words the download rule uses. */
enum class Transport { wifi, cellular, other, unavailable }

/** One attempt at one episode: asks the rule, fetches, and hands the file to the core to check and keep. */
class EpisodeDownloader(
    private val fetch: EpisodeFetch,
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    enum class Outcome { Done, Retry, Waiting }

    @Serializable
    data class Plan(val action: String, val url: String? = null)

    @Serializable
    private data class Start(val itemId: String, val userInitiated: Boolean, val transport: String, val wifiOnly: Boolean)
    @Serializable private data class Progress(val itemId: String, val bytes: Long, val expected: Long?)
    @Serializable private data class Finished(val itemId: String, val path: String, val ok: Boolean)
    @Serializable private data class Failed(val itemId: String, val reason: String)

    /** Records what was asked for and says what to do about it now. */
    suspend fun plan(itemId: String, userInitiated: Boolean, transport: Transport, wifiOnly: Boolean): Plan =
        SwiftCore.call<Start, Plan>("library.downloadStart", Start(itemId, userInitiated, transport.name, wifiOnly)).also { StoreChanges.changed() }

    suspend fun run(
        itemId: String, userInitiated: Boolean, transport: Transport, wifiOnly: Boolean, lastAttempt: Boolean,
    ): Outcome {
        val plan = plan(itemId, userInitiated, transport, wifiOnly)
        val url = plan.url
        if (plan.action != "download" || url == null) return if (plan.action == "none") Outcome.Done else Outcome.Waiting
        return try {
            val progress = ProgressThrottle(now)
            val result = fetch.fetch(itemId, url) { bytes, total ->
                // Every report makes every list read the Library again, so only a step worth drawing is one.
                if (progress.worthSaying(bytes, total)) {
                    SwiftCore.call<Progress, JsonObject>("library.downloadProgress", Progress(itemId, bytes, total))
                    StoreChanges.changed()
                }
            }
            SwiftCore.call<Finished, JsonObject>("library.downloadFinished", Finished(itemId, result.file.path, result.ok)).also { StoreChanges.changed() }
            Outcome.Done
        } catch (error: IOException) {
            if (!lastAttempt) return Outcome.Retry
            fail(itemId, error.message ?: "The download failed.")
            Outcome.Done
        } catch (error: CancellationException) {
            throw error
        } catch (error: IllegalArgumentException) {
            fail(itemId, "The podcast audio URL is invalid.")
            Outcome.Done
        }
    }

    private suspend fun fail(itemId: String, reason: String) {
        SwiftCore.call<Failed, JsonObject>("library.downloadFailed", Failed(itemId, reason)).also { StoreChanges.changed() }
    }
}

/** At most one report a second, and with a known length only when the whole percentage has moved. */
internal class ProgressThrottle(private val now: () -> Long) {
    private var at: Long? = null
    private var percent: Long? = null

    fun worthSaying(bytes: Long, total: Long?): Boolean {
        val time = now()
        val next = total?.takeIf { it > 0 }?.let { bytes * 100 / it }
        if (at?.let { time - it < 1_000 } == true || next != null && next == percent) return false
        at = time
        percent = next
        return true
    }
}
