package com.spokenmargins.player

import com.spokenmargins.contracts.NarrationEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.withContext
import java.io.File

/** A note rendered by the narrating voice. It is short, so all of it is made before the first word is played. */
class SystemNoteReader(private val narration: NarrationEngine, private val directory: File) : NoteReader {
    override suspend fun render(text: String, label: String): List<String> {
        val chunks = narration.narrateNote(text, label).toList().filter { it.pcm.isNotEmpty() }
        return withContext(Dispatchers.IO) {
            directory.deleteRecursively()
            chunks.mapIndexed { index, chunk -> File(directory, "$index.wav").also { writeWav(it, chunk.sampleRate, chunk.pcm) }.path }
        }
    }

    override fun heard(text: String, label: String) = narration.noteHeard(text, label)
}
