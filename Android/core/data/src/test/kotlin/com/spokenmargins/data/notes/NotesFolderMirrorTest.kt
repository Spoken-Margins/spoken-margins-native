package com.spokenmargins.data.notes

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException

/** A folder on disk standing in for the one Android gives. */
class DiskFolder(private val root: File) : NotesFolderAccess {
    var unreadable = setOf<String>()

    override fun list() = root.walkTopDown().filter { it.isFile && it.extension == "md" }.map {
        val path = it.relativeTo(root).invariantSeparatorsPath
        // No modification time, as some providers give, so every file is read each time.
        NotesFolderAccess.Entry(path, path, 0, it.length())
    }.toList()

    override fun read(entry: NotesFolderAccess.Entry): ByteArray {
        if (entry.path in unreadable) throw IOException("not downloaded")
        return File(root, entry.path).readBytes()
    }

    override fun write(name: String, existing: NotesFolderAccess.Entry?, bytes: ByteArray) = File(root, name).writeBytes(bytes)
    override fun delete(entry: NotesFolderAccess.Entry) { File(root, entry.path).delete() }
}

class NotesFolderMirrorTest {
    @get:Rule val temporary = TemporaryFolder()

    private fun setUp(): Triple<File, DiskFolder, NotesFolderMirror> {
        val vault = temporary.newFolder("vault")
        val access = DiskFolder(vault)
        return Triple(vault, access, NotesFolderMirror(access, File(temporary.root, "mirror")))
    }

    @Test fun onlyWhatTheWriterChangedGoesBack() {
        val (vault, _, mirror) = setUp()
        File(vault, "mine.md").writeText("mine")
        File(vault, "old.md").writeText("old")
        mirror.deliver { local ->
            File(local, "new.md").writeText("new")
            File(local, "old.md").delete()
        }
        assertEquals("mine", File(vault, "mine.md").readText())
        assertEquals("new", File(vault, "new.md").readText())
        assertFalse(File(vault, "old.md").exists())
    }

    @Test fun anEditMadeDuringTheWriteIsKept() {
        val (vault, _, mirror) = setUp()
        File(vault, "note.md").writeText("app's words")
        File(vault, "gone.md").writeText("app's words")
        mirror.deliver { local ->
            File(local, "note.md").writeText("app's new words")
            File(local, "gone.md").delete()
            File(vault, "note.md").writeText("typed just now")
            File(vault, "gone.md").writeText("typed just now")
        }
        assertEquals("typed just now", File(vault, "note.md").readText())
        assertEquals("typed just now", File(vault, "gone.md").readText())
    }

    @Test fun aFileThatCannotBeReadIsNeitherAbsentNorOverwritten() {
        val (vault, access, mirror) = setUp()
        File(vault, "cloud.md").writeText("only in the cloud")
        access.unreadable = setOf("cloud.md")
        mirror.deliver { local -> assertTrue(File(local, "cloud.md").exists()) }
        assertEquals("only in the cloud", File(vault, "cloud.md").readText())
    }
}
