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
    private val untrimmed = File(filesDir, "SpokenMargins/untrimmed-recordings")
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
        val id = idOf(path) ?: return@withContext
        val audio = File(path)
        // "stop margin" is at the very end. A time far from there is a recognizer counting from somewhere else.
        val length = M4a.durationMs(audio) ?: return@withContext
        if (length - atMs > MAX_CUT_MS) return@withContext
        // Word times are the recognizer's word for it, so what was recorded is kept too.
        runCatching {
            val original = File(untrimmed, "$id.m4a")
            if (!original.exists()) audio.copyTo(original)
            M4a.trim(audio, atMs)
        }
        Unit
    }

    /** The listener's own "discard" of a recording that never became a Margin; its note is what says it never did. */
    fun discardUnsaved(path: String) {
        val id = idOf(path) ?: return
        if (!noteFile(id).exists()) return
        File(path).delete()
        forget(id)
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
            // One recording that can't be put together (a full phone) stays as it is for the next launch.
            runCatching { recover(id) }.getOrNull()
        }
    }

    private fun recover(id: String): UnsavedRecording? {
        val note = readNote(id) ?: return null
        val draft = note.draft ?: return null
        val audio = audioFile(id)
        if (!audio.exists()) {
            val stream = File(drafts, "$id.aac")
            val frames = if (stream.exists()) M4a.framesFromAdts(stream) else emptyList()
            if (frames.isEmpty()) {
                forget(id)
                return null
            }
            M4a.write(frames, audio)
        }
        return UnsavedRecording(audio.path, draft)
    }

    private companion object {
        /** More than saying "stop margin" a few times and waiting for it to be heard. */
        const val MAX_CUT_MS = 10_000L
    }
}
