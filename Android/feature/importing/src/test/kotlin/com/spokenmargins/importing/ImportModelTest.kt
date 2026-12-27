package com.spokenmargins.importing

import com.spokenmargins.contracts.EpisodeChoice
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import com.spokenmargins.contracts.Pasted
import com.spokenmargins.contracts.ItemCollection
import com.spokenmargins.contracts.LibraryRepository
import com.spokenmargins.contracts.LinkList
import com.spokenmargins.contracts.fakes.FakeServices
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class ScriptedImporter(private val answer: (ImportRequest) -> ImportResult) : Importer {
    val asked = mutableListOf<ImportRequest>()
    override suspend fun import(request: ImportRequest): ImportResult {
        asked += request
        return answer(request)
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class ImportModelTest {
    @get:Rule val folder = TemporaryFolder()

    private fun copy(name: String): ImportRequest.File {
        val file = File(folder.newFolder(IncomingFiles.FOLDER_PREFIX + name), name).apply { writeText("x") }
        return ImportRequest.File(file.path, name, null)
    }

    @Test fun oneBadFileInABatchIsNamedAndTheOthersAreAdded() = runTest {
        val importer = ScriptedImporter {
            if ((it as ImportRequest.File).displayName == "bad.pdf") ImportResult.Failed("This PDF can't be read.")
            else ImportResult.Added("id-" + it.displayName, title = it.displayName)
        }
        val model = ImportModel(importer, this)
        val files = listOf(copy("a.txt"), copy("bad.pdf"), copy("b.txt"))
        model.add(files.map { Incoming(it) })
        advanceUntilIdle()
        assertEquals(listOf("a.txt", "b.txt"), model.state.value.added.map { it.title })
        assertEquals(listOf("bad.pdf\nThis PDF can't be read."), model.state.value.problems)
        assertNull(model.state.value.working)
        assertTrue("private copies are cleared", files.none { File(it.path).exists() })
    }

    @Test fun aClubInviteIsHandedToJoinAndNotImported() = runTest {
        var imports = 0
        val importer = object : Importer {
            override suspend fun import(request: ImportRequest): ImportResult = ImportResult.Added("id").also { imports++ }
            override suspend fun classify(content: String) = Pasted.ClubInvite("https://example.com/c/1#key")
        }
        for (handIn in listOf<ImportModel.() -> Unit>({ paste("invite") }, { addShared("invite", null) })) {
            val model = ImportModel(importer, this)
            model.handIn()
            advanceUntilIdle()
            assertEquals("https://example.com/c/1#key", model.state.value.invite)
            assertEquals(null, model.state.value.working)
        }
        assertEquals(0, imports)
    }

    @Test fun aPacketsCopyIsKeptForTheArrivalScreen() = runTest {
        val packet = copy("friend.spokenmargins")
        val model = ImportModel(ScriptedImporter { ImportResult.Packet(packet.path) }, this)
        model.add(packet)
        advanceUntilIdle()
        assertEquals(packet.path, model.state.value.packet)
        assertTrue(File(packet.path).exists())
    }

    @Test fun onlyTheImportersOwnCopiesAreEverDeleted() = runTest {
        val kept = File(folder.newFolder("ItemOriginals"), "original.pdf").apply { writeText("x") }
        val model = ImportModel(ScriptedImporter { ImportResult.Added("id") }, this)
        model.add(ImportRequest.File(kept.path, kept.name, null))
        advanceUntilIdle()
        assertTrue(kept.exists())
    }

    @Test fun choosingAnEpisodeImportsTheSameLinkWithItsAudioAddress() = runTest {
        val episode = EpisodeChoice("https://example.com/2.mp3", "Part two")
        val importer = ScriptedImporter {
            if ((it as ImportRequest.Link).audioURL == null) ImportResult.Choose(it.url, listOf(episode))
            else ImportResult.Added("item")
        }
        val model = ImportModel(importer, this)
        model.paste("https://example.com/show")
        advanceUntilIdle()
        assertEquals(listOf(episode), model.state.value.review?.episodes)
        model.choose(episode)
        advanceUntilIdle()
        assertEquals(ImportRequest.Link("https://example.com/show", episode.audioURL), importer.asked.last())
        assertNull(model.state.value.review)
        assertEquals(1, model.state.value.added.size)
    }

    @Test fun aSecondTapWhileAddingDoesNotAddTwice() = runTest {
        val importer = ScriptedImporter { ImportResult.Added("item") }
        val model = ImportModel(importer, this)
        model.paste("Some words to read.")
        model.paste("Some words to read.")
        model.add(ImportRequest.PlainText(null, "Other words."))
        advanceUntilIdle()
        assertEquals(1, importer.asked.size)
        assertFalse(model.state.value.working != null)
    }

    @Test fun aLinkListAddsItsLinksOffersItsShowsAndKeepsTheFailedOne() = runTest {
        val list = LinkList(
            "Sea",
            listOf(
                LinkList.Entry("https://example.com/a"), LinkList.Entry("https://example.com/gone"),
                LinkList.Entry("https://example.com/feed", "A show", follow = true),
            ),
        )
        val importer = object : Importer {
            override suspend fun linkList(path: String) = list
            override suspend fun import(request: ImportRequest): ImportResult {
                val url = (request as ImportRequest.Link).url
                return if (url.endsWith("gone")) ImportResult.Failed("This page is no longer there.") else ImportResult.Added(url)
            }
        }
        val saved = mutableListOf<Pair<String, List<String>>>()
        val library = object : LibraryRepository by FakeServices().library {
            override suspend fun saveCollection(id: String?, name: String, itemIds: List<String>): ItemCollection {
                saved += name to itemIds
                return ItemCollection("c", name, itemIds)
            }
        }
        val model = ImportModel(importer, this, library = library)
        model.add(copy("list.json"))
        advanceUntilIdle()
        assertEquals(listOf("Sea" to listOf("https://example.com/a")), saved)
        assertEquals(listOf("A show"), model.state.value.follows.map { it.title })
        assertEquals(1, model.state.value.problems.size)
        assertNull(model.state.value.working)
    }
}
