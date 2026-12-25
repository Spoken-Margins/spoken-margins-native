package com.spokenmargins.data.settings

import com.spokenmargins.contracts.StorageCategory
import com.spokenmargins.contracts.StorageReport
import java.io.File

/** The certificate file the Swift core reads for every request. It is rewritten at launch, so it stays. */
private const val ROOTS = "roots.pem"

private enum class Kind(val title: String, val reproducible: Boolean) {
    Library("Library", false),
    Recordings("Margins and recordings", false),
    Imports("Imported files", false),
    Downloads("Downloaded episodes", true),
    Voices("Downloaded voices", true),
    Prepared("Prepared on this phone", true),
    Temporary("Temporary files", true),
}

/** By the real folder names. A place not named here is counted as one that can't be made again: the safe mistake. */
private fun kindOf(path: List<String>): Kind {
    val top = path.first()
    return when {
        top.startsWith("library.sqlite") || top in setOf("datastore", "player.json", "notes") -> Kind.Library
        top == "SpokenMargins" && path.getOrNull(1) in setOf("interjections", "recording-drafts") -> Kind.Recordings
        top == "PodcastAudio" -> Kind.Downloads
        top == "voices" -> Kind.Voices
        else -> Kind.Imports
    }
}

/** The folder Android never backs up: voice models, prepared narration and the scan reader. Other things live there too. */
private fun noBackupKind(top: String): Kind = when (top) {
    "kitten" -> Kind.Voices
    "prepared-narration", "tessdata" -> Kind.Prepared
    else -> Kind.Library
}

private fun size(file: File): Long = file.walkTopDown().filter { it.isFile }.sumOf { it.length() }

/** What the app's private folders hold, by kind. */
fun measureStorage(files: File, cache: File, noBackup: File): StorageReport {
    val totals = mutableMapOf<Kind, Long>()
    fun add(kind: Kind, file: File) = totals.merge(kind, size(file), Long::plus)
    for (entry in files.listFiles().orEmpty()) {
        if (entry.name == "SpokenMargins") for (inner in entry.listFiles().orEmpty()) add(kindOf(listOf(entry.name, inner.name)), inner)
        else add(kindOf(listOf(entry.name)), entry)
    }
    for (entry in noBackup.listFiles().orEmpty()) add(noBackupKind(entry.name), entry)
    for (entry in cache.listFiles().orEmpty()) if (entry.name != ROOTS) add(Kind.Temporary, entry)
    val shown = Kind.entries.mapNotNull { kind -> totals[kind]?.takeIf { it > 0 }?.let { kind to it } }
    return StorageReport(
        protectedBytes = shown.filter { !it.first.reproducible }.sumOf { it.second },
        reproducibleBytes = shown.filter { it.first.reproducible }.sumOf { it.second },
        categories = shown.map { StorageCategory(it.first.title, it.second) },
    )
}

/** Empties the cache folder, which Android may empty at any time anyway. Nothing under the files folder is touched. */
fun clearReproducibleCache(cache: File) {
    for (entry in cache.listFiles().orEmpty()) if (entry.name != ROOTS) entry.deleteRecursively()
}
