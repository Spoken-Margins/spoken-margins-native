package com.spokenmargins.data.notes

import org.robolectric.RuntimeEnvironment
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.AIBrief
import com.spokenmargins.contracts.NotesFolder
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

/** The Kotlin service over the real Swift core. */
@RunWith(RobolectricTestRunner::class)
class AndroidNotesTest {
    private val context get() = RuntimeEnvironment.getApplication()
    private val secrets = object : SecretStore {
        val values = mutableMapOf<String, String>()
        override fun get(name: String) = values[name]
        override fun set(name: String, value: String?) { if (value == null) values.remove(name) else values[name] = value }
    }

    @Before fun open() = runBlocking {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        SwiftCore.open(context.filesDir, context.cacheDir)
    }

    @Test fun aFolderIsSavedChangedAndRemoved() = runBlocking {
        val vault = File(context.cacheDir, "vault").apply { mkdirs() }
        val notes = AndroidNotes(context, secrets) { DiskFolder(vault) }
        notes.saveFolder(NotesFolder("", "Vault", "content://vault"))
        val saved = notes.folders.first().single()
        assertTrue(saved.id.isNotEmpty())
        notes.saveFolder(saved.copy(starredOnly = true, onePerSource = true))
        notes.writeFolders()
        val changed = notes.folders.first().single()
        assertTrue(changed.starredOnly && changed.onePerSource)
        assertFalse(changed.failed)
        assertTrue(changed.status.orEmpty().contains("saved"))
        notes.removeFolder(changed.id)
        assertEquals(emptyList<NotesFolder>(), notes.folders.first())
    }

    @Test fun aDisconnectedServiceSendsNothing() = runBlocking {
        val notes = AndroidNotes(context, secrets) { DiskFolder(context.cacheDir) }
        assertTrue(notes.sendReadwise().failed)
        notes.connectReadwise(" token ")
        assertEquals("token", secrets.values["readwise"])
        assertTrue(notes.connections.value.readwise)
        notes.disconnectReadwise()
        assertFalse(notes.connections.value.readwise)
        assertTrue(secrets.values.isEmpty())
    }

    @Test fun aBriefAndAReplyCrossTheBridge() = runBlocking {
        val notes = AndroidNotes(context, secrets)
        assertTrue(notes.brief(AIBrief("newShows", "Birds", size = "handful")).contains("Birds"))
        val reply = notes.readReply("""{"schemaVersion":"spoken-margins.link-list.v1","entries":[{"url":"https://example.com/b","follow":true}]}""")
        assertTrue(reply.links.single().follow)
        assertTrue(notes.waitingRules().isEmpty)
    }

    @Test fun anAddedTranscriptTellsTheLibrary() = runBlocking {
        val notes = AndroidNotes(context, secrets)
        val file = File(context.cacheDir, "meeting.vtt").apply {
            writeText("WEBVTT\n\n00:00.000 --> 00:04.000\n<v Mara>We start with the tide tables.\n\n00:04.000 --> 00:09.000\n<v Sam>Then the harbour fees.\n")
        }
        val before = StoreChanges.version.value
        val result = notes.importTranscript(android.net.Uri.fromFile(file).toString())
        assertTrue(result.message.orEmpty(), result.itemId != null)
        assertEquals(before + 1, StoreChanges.version.value)
    }
}
