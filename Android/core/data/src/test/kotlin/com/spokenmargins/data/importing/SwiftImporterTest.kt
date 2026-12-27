package com.spokenmargins.data.importing

import android.content.Context
import android.content.pm.ApplicationInfo
import android.media.MediaMetadataRetriever
import android.net.Uri
import org.robolectric.RuntimeEnvironment
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.ItemText
import com.spokenmargins.contracts.LibraryItem
import com.spokenmargins.contracts.CLUB_INVITE_NOT_HERE
import com.spokenmargins.contracts.Pasted
import com.spokenmargins.contracts.StoreChanges
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowMediaMetadataRetriever
import org.robolectric.shadows.util.DataSource
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** The real importer over the real Swift core, built for this computer. Only the web view is stood in for. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class SwiftImporterTest {
    private val context: Context = RuntimeEnvironment.getApplication()
    private val importer = SwiftImporter(context) { error("no page is read in these tests") }

    @Before fun hasHostBuild() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    private fun file(name: String, write: (File) -> Unit): ImportRequest.File {
        val file = File(context.cacheDir, "in/$name").apply { parentFile!!.mkdirs() }
        write(file)
        return ImportRequest.File(file.path, name, null)
    }

    private fun zip(into: File, vararg entries: Pair<String, String>) = ZipOutputStream(into.outputStream()).use { out ->
        for ((name, text) in entries) {
            out.putNextEntry(ZipEntry(name))
            out.write(text.toByteArray())
            out.closeEntry()
        }
    }

    private suspend fun added(request: ImportRequest): ImportResult.Added {
        val result = importer.import(request)
        assertTrue("expected Added, got $result", result is ImportResult.Added)
        return result as ImportResult.Added
    }

    private suspend fun library() = SwiftCore.call<List<LibraryItem>>("library.list")

    @Test fun pastedTextIsAddedOnceAndReadsBack() = runTest {
        val before = StoreChanges.version.value
        val first = added(ImportRequest.PlainText("Tides", "The sea rises twice a day. The moon pulls it."))
        assertEquals("the Library is told to re-read", before + 1, StoreChanges.version.value)
        assertEquals("Tides", first.title)
        assertEquals(listOf(first.itemId), library().map { it.id })
    }

    @Test fun pasteSortsLinksFromTextTheWayIPhoneDoes() = runTest {
        assertEquals(Pasted.Link("https://example.com/essay"), importer.classify("  https://example.com/essay \n"))
        assertTrue(importer.classify("Two sentences. Neither is a link.") is Pasted.Text)
        assertTrue(importer.classify("   ") is Pasted.Unusable)
    }

    /** An invite that reaches Add or the share sheet opens Join; importing its page would keep the club's key. */
    @Test fun aPastedOrSharedClubInviteIsNeverImported() = runTest {
        // A made-up club: the id is the key's own, or the link reads as damaged.
        val id = "bf2465cad01515ce02beff6821f868f1"
        val link = "https://spokenmargins.proximitytoprogress.com/c/$id#PUa4qyBTd9qg6p_DJ6g00TMJ4qNRhIf5Se4FUdWMymQ"
        val message = "Join Thursday Readers on Spoken Margins\n$link"
        context.applicationInfo.flags = context.applicationInfo.flags or ApplicationInfo.FLAG_DEBUGGABLE
        for (text in listOf(link, message)) {
            val found = importer.classify(text)
            assertTrue("$found for $text", found is Pasted.ClubInvite && found.link.contains("/c/$id#"))
        }
        assertTrue(importer.classify(link.substringBefore('#')) is Pasted.Unusable)
        context.applicationInfo.flags = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE.inv()
        assertEquals(Pasted.Unusable(CLUB_INVITE_NOT_HERE), importer.classify(message))
    }

    @Test fun aMarkdownFileIsTitledByItsHeadingAndReimportingItReopensIt() = runTest {
        val note = file("note.md") { it.writeText("# The Tide Tables\n\nHigh water comes later each day.\n") }
        val first = added(note)
        assertFalse(first.alreadyHere)
        val again = added(note)
        assertTrue(again.alreadyHere)
        assertEquals(first.itemId, again.itemId)
        assertEquals(1, library().size)
    }

    @Test fun aFileWithNoExtensionIsReadByItsDeclaredType() = runTest {
        val request = file("Shared note") { it.writeText("A note from another app, long enough to be read aloud.") }
        added(request.copy(mimeType = "text/plain"))
    }

    @Test fun aWordFileIsAddedAndItsOriginalKept() = runTest {
        val word = file("memo.docx") {
            zip(
                it,
                "[Content_Types].xml" to """<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>""",
                "word/document.xml" to """<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Harbour notes for the week.</w:t></w:r></w:p></w:body></w:document>""",
            )
        }
        added(word)
        assertEquals(listOf("original.docx"), File(context.filesDir, "ItemOriginals").walk().filter { it.isFile }.map { it.name }.toList())
    }

    @Test fun anEpubTakesItsTitleFromTheBookAndIsReadAloud() = runTest {
        val book = file("download (3).epub") {
            zip(
                it,
                "mimetype" to "application/epub+zip",
                "META-INF/container.xml" to """<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""",
                "book.opf" to """<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">book-1</dc:identifier><dc:title>The Lighthouse</dc:title><dc:language>en</dc:language><dc:creator>A. Keeper</dc:creator></metadata><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine><itemref idref="c1"/></spine></package>""",
                "nav.xhtml" to """<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol><li><a href="c1.xhtml">One</a></li></ol></nav></body></html>""",
                "c1.xhtml" to """<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>One</title></head><body><h1>One</h1><p>The lamp was lit at dusk and tended until morning.</p></body></html>""",
            )
        }
        val item = added(book)
        assertEquals("The Lighthouse", item.title)
        assertEquals(1, File(context.filesDir, "SourceDocuments").walk().count { it.isFile })

        // The player reads an item of kind Text aloud and looks for a recording for any other (#7006).
        assertEquals(ItemKind.Text, library().single { it.id == item.itemId }.kind)
        val id = mapOf("itemId" to item.itemId)
        assertTrue(SwiftCore.call<Map<String, String>, ItemText>("library.text", id).text.contains("The lamp was lit at dusk"))
        val chapters = SwiftCore.call<Map<String, String>, List<Chapter>>("map.chapters", id)
        assertEquals(listOf("One"), chapters.map { it.title })
        assertTrue("a chapter of a book sits at a place in its words: $chapters", chapters.all { it.charStart != null && it.startMs == null })
    }

    @Test fun aPdfsWordsReachTheLibrary() = runTest {
        PDFBoxResourceLoader.init(context)
        val pdf = file("paper.pdf") { target ->
            PDDocument().use { document ->
                val page = PDPage()
                document.addPage(page)
                PDPageContentStream(document, page).use { stream ->
                    var y = 700f
                    for (line in listOf("The harbour was quiet in the early morning, and the boats", "waited at their moorings for the tide to turn again.")) {
                        stream.beginText()
                        stream.setFont(PDType1Font.HELVETICA, 12f)
                        stream.newLineAtOffset(72f, y)
                        stream.showText(line)
                        stream.endText()
                        y -= 16f
                    }
                }
                document.save(target)
            }
        }
        val item = added(pdf)
        val stored = library().single { it.id == item.itemId }
        assertTrue("characters: ${stored.textCharacterCount}", (stored.textCharacterCount ?: 0) > 90)
    }

    @Test fun aDamagedPdfSaysSoAndAddsNothing() = runTest {
        val result = importer.import(file("broken.pdf") { it.writeText("not a pdf") })
        assertTrue(result is ImportResult.Failed)
        assertEquals(0, library().size)
    }

    @Test fun audioIsAddedOnceWithItsTags() = runTest {
        val audio = file("chapter one.mp3") { it.writeBytes(ByteArray(2_048) { index -> index.toByte() }) }
        val source = DataSource.toDataSource(context, Uri.fromFile(File(audio.path)))
        ShadowMediaMetadataRetriever.addMetadata(source, MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO, "yes")
        ShadowMediaMetadataRetriever.addMetadata(source, MediaMetadataRetriever.METADATA_KEY_DURATION, "61000")
        ShadowMediaMetadataRetriever.addMetadata(source, MediaMetadataRetriever.METADATA_KEY_TITLE, "Chapter One")
        assertEquals("Chapter One", added(audio).title)
        assertTrue(importer.import(audio) is ImportResult.Failed)
        assertEquals(1, library().size)
    }

    @Test fun aPacketGoesToTheArrivalScreenAndUnknownTypesAreRefused() = runTest {
        val packet = file("from a friend.spokenmargins") { it.writeText("x") }
        assertEquals(ImportResult.Packet(packet.path), importer.import(packet))
        assertTrue(importer.import(file("photo.heic") { it.writeText("x") }) is ImportResult.Failed)
        assertEquals(0, library().size)
    }

    @Test fun aLinkThatIsNotAWebAddressIsRefused() = runTest {
        assertTrue(importer.import(ImportRequest.Link("not a link")) is ImportResult.Failed)
    }
}
