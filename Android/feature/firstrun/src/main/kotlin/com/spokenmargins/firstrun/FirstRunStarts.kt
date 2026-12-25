package com.spokenmargins.firstrun

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.provider.OpenableColumns
import com.spokenmargins.contracts.FeedEpisode
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Services
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import java.io.File
import java.io.InputStream

internal const val SAMPLE_PAPER = "ten-simple-rules-for-reading-a-scientific-paper.pdf"
internal const val WELCOME_AUDIO = "welcome-piece.m4a"
internal const val WELCOME_TEXT = "welcome-piece.md"

internal fun isOffline(context: Context): Boolean {
    val manager = context.getSystemService(ConnectivityManager::class.java) ?: return false
    val network = manager.activeNetwork ?: return true
    // Unknown counts as online: nothing is blocked on a guess.
    return manager.getNetworkCapabilities(network)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == false
}

private val Address = Regex("""https?://[^\s<>"]+""", RegexOption.IGNORE_CASE)

/** The first web address in what was pasted, without the punctuation a sentence leaves after it. */
internal fun linkIn(pasted: String?): String? = Address.find(pasted.orEmpty())?.value?.trimEnd('.', ',', ')', ']', '!', '?', ';', ':', '\'')

private suspend fun copy(context: Context, name: String, open: () -> InputStream): String = withContext(Dispatchers.IO) {
    // Only the last part of a name another app gave: it must not choose where the copy goes.
    val safe = File(name).name.takeUnless { it.isBlank() || it == "." || it == ".." } ?: "document"
    val into = File(context.cacheDir, "first-run").apply { mkdirs() }.resolve(safe)
    open().use { input -> into.outputStream().use { input.copyTo(it) } }
    into.path
}

internal suspend fun copyAsset(context: Context, name: String) = copy(context, name) { context.assets.open(name) }

internal suspend fun pickedFile(context: Context, uri: Uri): ImportRequest.File {
    val name = withContext(Dispatchers.IO) {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    } ?: uri.lastPathSegment ?: "document"
    val path = copy(context, name) { context.contentResolver.openInputStream(uri) ?: error("The file can't be read.") }
    return ImportRequest.File(path, name, context.contentResolver.getType(uri))
}

/** The welcome recording, or its text when a recording can't be added. */
internal suspend fun importWelcome(context: Context, services: Services): ImportResult {
    val recorded = services.importer.import(ImportRequest.File(copyAsset(context, WELCOME_AUDIO), "Welcome to Spoken Margins.m4a", "audio/mp4"))
    if (recorded !is ImportResult.Failed) return recorded
    val text = withContext(Dispatchers.IO) { context.assets.open(WELCOME_TEXT).bufferedReader().use { it.readText() } }
    return services.importer.import(ImportRequest.PlainText("Welcome to Spoken Margins", text.substringAfter('\n').trim()))
}

/** Follows a show and puts its newest episode in the Library. */
internal suspend fun newestEpisodeItem(services: Services, feedURL: String): String {
    val source = services.following.follow(feedURL)
    var episodes: List<FeedEpisode> = services.following.episodes(source.id).first()
    if (episodes.isEmpty()) {
        services.following.refresh(force = true)
        episodes = services.following.episodes(source.id).first()
    }
    // ISO 8601 dates sort as text.
    val newest = episodes.maxByOrNull { it.publishedAt.orEmpty() } ?: error("That show has no episodes to play.")
    return newest.itemId ?: services.following.addToLibrary(newest.id)
}
