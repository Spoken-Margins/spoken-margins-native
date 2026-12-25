package com.spokenmargins.data.importing

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.LibraryItem
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.image.LosslessFactory
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.io.File

/**
 * A scan, read with the real Tesseract and the real Swift core. The page pictures are drawn by the test, since this
 * computer has no Android PDF renderer; the PDF's own pictures are what tells Swift it is a scan.
 */
@RunWith(RobolectricTestRunner::class)
class ScannedPdfTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    @Before fun hasHostBuild() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    private fun picture(vararg lines: String): Bitmap {
        val bitmap = Bitmap.createBitmap(1224, 1584, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(Color.WHITE)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK; textSize = 34f }
        lines.forEachIndexed { index, line -> canvas.drawText(line, 120f, 260f + index * 56f, paint) }
        return bitmap
    }

    private fun scan(pages: List<Bitmap>): ImportRequest.File {
        PDFBoxResourceLoader.init(context)
        val file = File(context.cacheDir, "scan.pdf")
        PDDocument().use { document ->
            for (picture in pages) {
                val page = PDPage(PDRectangle.LETTER)
                document.addPage(page)
                val image = LosslessFactory.createFromImage(document, picture)
                PDPageContentStream(document, page).use { it.drawImage(image, 0f, 0f, 612f, 792f) }
            }
            document.save(file)
        }
        return ImportRequest.File(file.path, "scan.pdf", "application/pdf")
    }

    private fun importer(pages: List<Bitmap>, asked: MutableList<Int>) = SwiftImporter(
        context, pages = { error("no page is read") },
        images = {
            object : PageImages {
                override fun page(index: Int): Bitmap {
                    asked += index
                    return pages[index].copy(Bitmap.Config.ARGB_8888, false)
                }
                override fun close() = Unit
            }
        },
    )

    @Test fun aScansWordsReachTheLibrary() = runTest {
        val pages = listOf(
            picture("The harbour was quiet in the early morning,", "and the boats waited for the tide to turn."),
            picture("By noon the water had risen over the old stones", "and every mooring line was pulled tight."),
        )
        val asked = mutableListOf<Int>()
        val result = importer(pages, asked).import(scan(pages))
        assertTrue("got $result", result is ImportResult.Added)
        assertEquals(listOf(0, 1), asked)
        val text = SwiftCore.call<kotlinx.serialization.json.JsonObject, kotlinx.serialization.json.JsonObject>(
            "library.item", kotlinx.serialization.json.JsonObject(
                mapOf("id" to kotlinx.serialization.json.JsonPrimitive((result as ImportResult.Added).itemId)),
            ),
        ).toString()
        for (words in listOf("harbour was quiet", "tide to turn", "mooring line")) assertTrue("$words in $text", words in text)
    }

    @Test fun aBlankScanSaysNoTextWasFound() = runTest {
        val pages = listOf(picture())
        val result = importer(pages, mutableListOf()).import(scan(pages))
        assertEquals(ImportResult.Failed("No readable text was found in this PDF."), result)
        assertEquals(0, SwiftCore.call<List<LibraryItem>>("library.list").size)
    }
}
