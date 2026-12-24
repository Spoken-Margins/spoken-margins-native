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
    Temporary("Temporary files", true),
}

/** A file whose place says nothing is counted as one that can't be made again: the safe mistake. */
private fun kindOf(topName: String): Kind {
    val name = topName.lowercase()
    return when {
        name.startsWith("library.sqlite") || name == "datastore" -> Kind.Library
        "record" in name || "margin" in name -> Kind.Recordings
        name.startsWith("voice") || name.startsWith("model") -> Kind.Voices
        name.startsWith("download") -> Kind.Downloads
        else -> Kind.Imports
    }
}

private fun size(file: File): Long = file.walkTopDown().filter { it.isFile }.sumOf { it.length() }

/** What the app's two private folders hold, by kind. */
fun measureStorage(files: File, cache: File): StorageReport {
    val totals = mutableMapOf<Kind, Long>()
    for (entry in files.listFiles().orEmpty()) totals.merge(kindOf(entry.name), size(entry), Long::plus)
    for (entry in cache.listFiles().orEmpty()) totals.merge(Kind.Temporary, size(entry), Long::plus)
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
