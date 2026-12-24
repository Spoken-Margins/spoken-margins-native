package com.spokenmargins.data.notes

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File
import java.io.IOException
import java.security.MessageDigest

/** The listener's chosen folder, as much of it as notes need: Markdown files, by path from its root. */
interface NotesFolderAccess {
    class Entry(val path: String, val id: String, val modified: Long, val size: Long)

    /** Every `.md` file. Throws when the folder can't be listed. */
    fun list(): List<Entry>
    fun read(entry: Entry): ByteArray
    /** Creates or replaces the file called [name] at the folder's root. */
    fun write(name: String, existing: Entry?, bytes: ByteArray)
    fun delete(entry: Entry)
}

/**
 * A local copy of the folder for the iPhone app's note writer, which works on plain files. [deliver] copies the folder
 * in, lets the writer run, and copies back only what the writer changed, and only over bytes it saw.
 */
class NotesFolderMirror(private val access: NotesFolderAccess, private val directory: File) {
    private val index = File(directory.path + ".index")

    fun <T> deliver(write: (File) -> T): T {
        val before = pull()
        val result = write(directory)
        push(before)
        return result
    }

    private class Seen(val entry: NotesFolderAccess.Entry, val digest: String)

    private fun pull(): Map<String, Seen> {
        directory.mkdirs()
        val cached = runCatching {
            index.readLines().associate { line -> line.split('\t').let { it[0] to (it[1] to it[2]) } }
        }.getOrDefault(emptyMap())
        val seen = mutableMapOf<String, Seen>()
        val stamps = mutableListOf<String>()
        for (entry in access.list()) {
            val local = File(directory, entry.path)
            if (!local.canonicalPath.startsWith(directory.canonicalPath + File.separator)) continue
            local.parentFile?.mkdirs()
            val stamp = "${entry.modified}" to "${entry.size}"
            if (entry.modified <= 0 || cached[entry.path] != stamp || !local.isFile) {
                // A file that can't be read must not look absent, or the writer would write over it. Bytes that aren't
                // text are never the app's own, so the writer leaves them alone.
                val bytes = runCatching { access.read(entry) }.getOrNull()
                local.writeBytes(bytes ?: byteArrayOf(-1))
                if (bytes != null) stamps += "${entry.path}\t${stamp.first}\t${stamp.second}"
            } else {
                stamps += "${entry.path}\t${stamp.first}\t${stamp.second}"
            }
            seen[entry.path] = Seen(entry, digest(local.readBytes()))
        }
        files().filterNot { it in seen }.forEach { File(directory, it).delete() }
        index.writeText(stamps.joinToString("\n"))
        return seen
    }

    private fun push(before: Map<String, Seen>) {
        var failure: Exception? = null
        val after = files().toSet()
        // The writer only writes and removes files at the root.
        for (path in after.filterNot { '/' in it }) {
            val bytes = File(directory, path).readBytes()
            val old = before[path]
            if (old != null && old.digest == digest(bytes)) continue
            try {
                // Edited between the copy and now: leave it. The next pass sees the edit.
                if (old != null && digest(access.read(old.entry)) != old.digest) continue
                access.write(path, old?.entry, bytes)
            } catch (error: Exception) {
                failure = error
            }
        }
        for ((path, old) in before) {
            if (path in after) continue
            try {
                if (digest(access.read(old.entry)) == old.digest) access.delete(old.entry)
            } catch (error: Exception) {
                failure = error
            }
        }
        // Read everything again next time: the copy may now differ from the folder.
        if (failure != null) {
            index.delete()
            throw IOException("Some notes couldn't be written to the folder.", failure)
        }
    }

    private fun files(): List<String> =
        directory.walkTopDown().filter { it.isFile }.map { it.relativeTo(directory).invariantSeparatorsPath }.toList()

    private fun digest(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
}

/** A folder picked with Android's folder picker. */
class SafNotesFolder(private val context: Context, private val tree: Uri) : NotesFolderAccess {
    private val root get() = DocumentsContract.getTreeDocumentId(tree)

    override fun list(): List<NotesFolderAccess.Entry> = buildList { walk(root, "", 0, this) }

    private fun walk(folder: String, prefix: String, depth: Int, into: MutableList<NotesFolderAccess.Entry>) {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, folder)
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE)
        val cursor = context.contentResolver.query(children, columns, null, null, null)
            ?: throw IOException("The notes folder can't be opened. Choose it again.")
        cursor.use {
            while (it.moveToNext()) {
                val id = it.getString(0)
                val name = it.getString(1) ?: continue
                if (it.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) {
                    // Hidden folders (.obsidian, .trash) hold no notes of the listener's.
                    if (depth < 8 && !name.startsWith(".")) walk(id, "$prefix$name/", depth + 1, into)
                } else if (name.endsWith(".md", ignoreCase = true)) {
                    into += NotesFolderAccess.Entry(prefix + name, id, it.getLong(3), it.getLong(4))
                }
            }
        }
    }

    private fun uri(id: String) = DocumentsContract.buildDocumentUriUsingTree(tree, id)

    override fun read(entry: NotesFolderAccess.Entry): ByteArray =
        context.contentResolver.openInputStream(uri(entry.id))?.use { it.readBytes() } ?: throw IOException(entry.path)

    override fun write(name: String, existing: NotesFolderAccess.Entry?, bytes: ByteArray) {
        val target = existing?.let { uri(it.id) }
            // "application/octet-stream" keeps the provider from adding its own extension to the name.
            ?: DocumentsContract.createDocument(context.contentResolver, uri(root), "application/octet-stream", name)
            ?: throw IOException(name)
        context.contentResolver.openOutputStream(target, "wt")?.use { it.write(bytes) } ?: throw IOException(name)
    }

    override fun delete(entry: NotesFolderAccess.Entry) {
        DocumentsContract.deleteDocument(context.contentResolver, uri(entry.id))
    }
}
