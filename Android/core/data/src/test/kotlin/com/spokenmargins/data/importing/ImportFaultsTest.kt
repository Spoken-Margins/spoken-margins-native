package com.spokenmargins.data.importing

import android.content.Context
import android.graphics.Bitmap
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.LibraryItem
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.common.PDStream
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.io.File

/** Bad input has to end in a sentence, and a revised paste has to stay a draft of the first. */
@RunWith(RobolectricTestRunner::class)
class ImportFaultsTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    @Before fun hasHostBuild() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    private fun pdf(name: String, page: (PDDocument, PDPage) -> Unit): ImportRequest.File {
        PDFBoxResourceLoader.init(context)
        val file = File(context.cacheDir, name)
        PDDocument().use { document ->
            val sheet = PDPage()
            document.addPage(sheet)
            page(document, sheet)
            document.save(file)
        }
        return ImportRequest.File(file.path, name, "application/pdf")
    }

    @Test fun anUnexpectedErrorWhileReadingIsASentenceNotACrash() = runTest {
        val importer = SwiftImporter(
            context, pages = { error("no page") },
            images = { throw IllegalStateException("the renderer gave up") },
        )
        val result = importer.import(pdf("blank.pdf") { _, _ -> })
        assertEquals(ImportResult.Failed("Something went wrong. Try again."), result)
    }

    @Test fun aDamagedPageIsNotCalledAFailedDownload() = runTest {
        val damaged = pdf("damaged.pdf") { document, page ->
            val stream = PDStream(document)
            stream.createOutputStream().use { it.write("BT ET".toByteArray()) }
            stream.cosObject.setItem(COSName.FILTER, COSName.getPDFName("NoSuchFilter"))
            page.setContents(stream)
        }
        val result = SwiftImporter(context, pages = { error("no page") }).import(damaged)
        assertEquals(ImportResult.Failed("The PDF could not be opened."), result)
    }

    @Test fun aListThatCannotBeLookedAtIsNotAThrow() = runTest {
        assertNull(SwiftImporter(context, pages = { error("no page") }).linkList("/no/such/list.json"))
    }

    @Test fun aBlankPageKeepsItsNumber() {
        PDFBoxResourceLoader.init(context)
        val file = File(context.cacheDir, "two.pdf")
        PDDocument().use { document ->
            document.addPage(PDPage())
            val second = PDPage()
            document.addPage(second)
            PDPageContentStream(document, second).use {
                it.beginText()
                it.setFont(PDType1Font.HELVETICA, 12f)
                it.newLineAtOffset(72f, 700f)
                it.showText("Words on the second page.")
                it.endText()
            }
            document.save(file)
        }
        val pages = PdfReader(context).read(file).pages
        assertEquals(listOf(0, 1), pages.map { it.lines.size })
    }

    @Test fun aRevisedPasteIsLinkedAsTheNextDraft() = runTest {
        val importer = SwiftImporter(context, pages = { error("no page") })
        val paragraphs = (1..12).map { "Paragraph $it says that the harbour master keeps a careful ledger of every tide and boat." }
        importer.import(ImportRequest.PlainText("Ledger", paragraphs.joinToString("\n\n")))
        val revised = paragraphs.toMutableList().apply { this[3] = "This paragraph was rewritten from the start for the second draft." }
        val second = importer.import(ImportRequest.PlainText("Ledger", revised.joinToString("\n\n")))
        assertTrue("$second", second is ImportResult.Added)
        val rows = SwiftCore.call<List<JsonObject>>("library.list")
        assertEquals(2, rows.size)
        assertEquals(
            "draft numbers: $rows", listOf(1, 2),
            rows.mapNotNull { (it["draftNumber"] as? JsonPrimitive)?.content?.toInt() }.sorted(),
        )
    }
}
