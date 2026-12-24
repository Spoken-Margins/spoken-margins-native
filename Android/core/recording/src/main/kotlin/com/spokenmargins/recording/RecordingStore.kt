package com.spokenmargins.recording

import com.spokenmargins.contracts.MarginDraft
import com.spokenmargins.contracts.RecordingFiles
import com.spokenmargins.contracts.UnsavedRecording
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File
import java.util.UUID

/**
 * The recordings' files, under the app's files folder where the iPhone's are under Application Support. Beside them,
 * one small note per recording that isn't a stored Margin yet, so a killed app loses nothing (#951). The notes are not
 * part of the database.
 */
class RecordingStore(filesDir: File) : RecordingFiles {
    private val recordings = File(filesDir, "SpokenMargins/interjections")
    private val drafts = File(filesDir, "SpokenMargins/recording-drafts")
    private val json = Json { ignoreUnknownKeys = true }

    /** The recording being made now, which recovery must leave alone. */
    @Volatile private var live: String? = null

    @Serializable
    private data class Note(val draft: MarginDraft? = null, val byPhrase: Boolean = false)

    /** One recording being made. Frames go to disk as they arrive. */
    inner class Take internal constructor(val id: String, private var draft: MarginDraft?) {
        private val stream = File(drafts, "$id.aac")
        private val output = stream.apply { parentFile!!.mkdirs() }.outputStream()
        @Volatile var frames = 0
            private set
        private var open = true

        @Synchronized fun add(frame: ByteArray) {
            if (!open) return
            output.write(M4a.adts(frame))
            frames += 1
        }

        @Synchronized private fun close() {
            if (open) output.close()
            open = false
        }

        /** The listener changed where this Margin belongs while recording, so recovery saves it there too. */
        @Synchronized fun update(changed: MarginDraft) {
            draft = changed
            if (open) writeNote(id, Note(changed))
        }

        /** Closes the recording as an .m4a. Null when it took in nothing. The note stays until [saved]. */
        fun finish(byPhrase: Boolean): File? {
            close()
            val kept = M4a.framesFromAdts(stream)
            if (kept.isEmpty()) {
                discard()
                return null
            }
            val audio = audioFile(id)
            M4a.write(kept, audio)
            writeNote(id, Note(draft, byPhrase))
            live = null
            return audio
        }

        /** Throws the recording away: the listener cancelled, or it holds nothing. */
        fun discard() {
            close()
            forget(id)
            live = null
        }
    }

    fun begin(draft: MarginDraft?): Take {
        val id = UUID.randomUUID().toString()
        live = id
        writeNote(id, Note(draft))
        return Take(id, draft)
    }

    private fun audioFile(id: String) = File(recordings, "$id.m4a")
    private fun noteFile(id: String) = File(drafts, "$id.json")
    private fun writeNote(id: String, note: Note) {
        drafts.mkdirs()
        val partial = File(drafts, "$id.json.partial")
        partial.writeText(json.encodeToString(Note.serializer(), note))
        partial.renameTo(noteFile(id))
    }

    private fun readNote(id: String): Note? =
        runCatching { json.decodeFromString(Note.serializer(), noteFile(id).readText()) }.getOrNull()

    private fun forget(id: String) {
        noteFile(id).delete()
        File(drafts, "$id.aac").delete()
    }

    private fun idOf(path: String) = File(path).takeIf { it.parentFile == recordings }?.name?.removeSuffix(".m4a")

    override fun durationMs(path: String): Long? = M4a.durationMs(File(path))

    override suspend fun trim(path: String, atMs: Long) = withContext(Dispatchers.IO) {
        // Only a recording made here is rewritten; anything else is left as it is.
        if (idOf(path) != null) runCatching { M4a.trim(File(path), atMs) }
        Unit
    }

    override fun endedByPhrase(path: String): Boolean = idOf(path)?.let(::readNote)?.byPhrase == true

    override fun saved(path: String) {
        idOf(path)?.let(::forget)
    }

    /**
     * What an earlier run recorded and never saved. A recording with no place (the app didn't say where it belonged)
     * is kept on disk and not guessed at.
     */
    override suspend fun unsaved(): List<UnsavedRecording> = withContext(Dispatchers.IO) {
        drafts.listFiles { file -> file.name.endsWith(".json") }.orEmpty().sortedBy { it.lastModified() }.mapNotNull { file ->
            val id = file.name.removeSuffix(".json")
            if (id == live) return@mapNotNull null
            val note = readNote(id) ?: return@mapNotNull null
            val draft = note.draft ?: return@mapNotNull null
            val audio = audioFile(id)
            if (!audio.exists()) {
                val stream = File(drafts, "$id.aac")
                val frames = if (stream.exists()) M4a.framesFromAdts(stream) else emptyList()
                if (frames.isEmpty()) {
                    forget(id)
                    return@mapNotNull null
                }
                M4a.write(frames, audio)
            }
            UnsavedRecording(audio.path, draft)
        }
    }
}
