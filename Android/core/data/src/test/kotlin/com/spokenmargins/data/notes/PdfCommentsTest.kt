package com.spokenmargins.data.notes

import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationText
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationTextMarkup
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class PdfCommentsTest {
    @get:Rule val temporary = TemporaryFolder()
    private val context get() = RuntimeEnvironment.getApplication()

    private fun pdf(): File {
        PDFBoxResourceLoader.init(context)
        val file = temporary.newFile("paper.pdf")
        PDDocument().use { document ->
            // A crop box away from the origin, as scanned and journal PDFs often have.
            val page = PDPage(PDRectangle(50f, 40f, 500f, 700f))
            document.addPage(page)
            PDPageContentStream(document, page).use { content ->
                content.beginText()
                content.setFont(PDType1Font.HELVETICA, 12f)
                content.newLineAtOffset(100f, 600f)
                content.showText("The sea was the first clock.")
                content.newLineAtOffset(0f, -20f)
                content.showText("Harbours kept their hours by it.")
                content.endText()
            }
            document.save(file)
        }
        return file
    }

    @Test fun aSentenceIsHighlightedWhereItIsAndTheSourceIsNotTouched() {
        val source = pdf()
        val before = source.readBytes()
        val out = temporary.newFile("out.pdf")
        PdfComments.open(context, source).use { comments ->
            val text = comments.pages.single().text
            val start = text.indexOf("Harbours")
            val written = comments.write(
                listOf(PdfSpot("m1", 0, start, start + "Harbours kept".length), PdfSpot("m2", 0, note = listOf(68.0, 700.0, 24.0, 24.0))),
                mapOf("m1" to "Yes.", "m2" to "A page note."), "Cole", out,
            )
            assertEquals(2, written)
        }
        assertArrayEquals(before, source.readBytes())
        PDDocument.load(out).use { document ->
            val annotations = document.getPage(0).annotations
            val highlight = annotations.filterIsInstance<PDAnnotationTextMarkup>().single()
            assertEquals("Yes.", highlight.contents)
            assertEquals("Cole", highlight.titlePopup)
            // The quad is where the words are; the rectangle around it is wider, for the rounded ends.
            // The second line's baseline is at y 580, starting at x 100.
            val quad = highlight.quadPoints
            assertEquals(8, quad.size)
            assertEquals(100f, quad[0], 0.5f)
            assertEquals(100f, quad[4], 0.5f)
            assertTrue(quad.contentToString(), quad[1] > 586f && quad[1] < 600f && quad[5] < 580f && quad[5] > 574f)
            assertTrue(quad.contentToString(), quad[2] - quad[0] in 60f..100f)
            assertEquals("A page note.", annotations.filterIsInstance<PDAnnotationText>().single().contents)
        }
    }
}
