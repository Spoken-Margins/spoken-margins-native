package com.spokenmargins.data.notes

import org.robolectric.RuntimeEnvironment
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.AIBrief
import com.spokenmargins.contracts.NotesFolder
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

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

    @Test fun aMarginIsExportedByTheIdAScreenHolds() = runBlocking {
        val item = SwiftCore.call<TextIn, Added>("library.addText", TextIn("Tides", "The sea was the first clock."))
        val margin = SwiftCore.call<WrittenIn, Added>("margins.addWritten", WrittenIn(item.id, emptyMap(), "Clocks came from water."))
        assertTrue(margin.id.contains("::"))
        val file = AndroidNotes(context, secrets).exportMargin(margin.id).single()
        assertEquals("text/markdown", file.mimeType)
        assertTrue(file.uri.startsWith("content://"))
        assertTrue(File(file.path).readText().contains("Clocks came from water."))
    }

    /** The app and the background worker each make their own service; only one of them may be in the folder. */
    @Test fun twoServicesNeverWriteAFolderAtOnce() = runBlocking {
        val vault = File(context.cacheDir, "shared-vault").apply { mkdirs() }
        val inside = AtomicInteger()
        val most = AtomicInteger()
        val access = { _: String ->
            object : NotesFolderAccess by DiskFolder(vault) {
                override fun list(): List<NotesFolderAccess.Entry> {
                    most.accumulateAndGet(inside.incrementAndGet(), ::maxOf)
                    Thread.sleep(150)
                    inside.decrementAndGet()
                    return emptyList()
                }
            }
        }
        val app = AndroidNotes(context, secrets, access)
        val worker = AndroidNotes(context, secrets, access)
        app.saveFolder(NotesFolder("shared", "Vault", "content://vault"))
        coroutineScope {
            launch(Dispatchers.Default) { app.writeFolders() }
            launch(Dispatchers.Default) { worker.writeFolders() }
        }
        app.removeFolder("shared")
        assertEquals(1, most.get())
    }

    @Test fun aSecondSendWaitsForTheFirst() = runBlocking {
        for (service in listOf("readwise", "zotero")) {
            val entered = CountDownLatch(1)
            val release = CountDownLatch(1)
            val reads = AtomicInteger()
            var armed = false
            val slow = object : SecretStore {
                override fun get(name: String): String? {
                    if (armed && reads.incrementAndGet() == 1) { entered.countDown(); release.await(5, TimeUnit.SECONDS) }
                    return null
                }
                override fun set(name: String, value: String?) {}
            }
            val app = AndroidNotes(context, slow)
            val worker = AndroidNotes(context, slow)
            armed = true
            suspend fun AndroidNotes.send() = if (service == "readwise") sendReadwise() else sendZotero()
            coroutineScope {
                launch(Dispatchers.Default) { app.send() }
                assertTrue(entered.await(5, TimeUnit.SECONDS))
                val second = launch(Dispatchers.Default) { worker.send() }
                delay(300)
                assertEquals(service, 1, reads.get())
                release.countDown()
                second.join()
            }
            assertEquals(service, 2, reads.get())
        }
    }

    @Serializable private data class TextIn(val title: String, val text: String)
    @Serializable private data class WrittenIn(val itemId: String, val place: Map<String, Int>, val text: String)
    @Serializable private data class Added(val id: String)
}
