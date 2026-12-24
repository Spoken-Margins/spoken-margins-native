package com.spokenmargins.data.notes

import android.content.Context
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.color.PDColor
import com.tom_roush.pdfbox.pdmodel.graphics.color.PDDeviceRGB
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationText
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationTextMarkup
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import kotlinx.serialization.Serializable
import java.io.File
import java.util.GregorianCalendar
import kotlin.math.hypot

/** A page as the iPhone's locator needs it. */
@Serializable
data class PdfPageText(val text: String, val x: Double, val y: Double, val width: Double, val height: Double, val rotation: Int)

@Serializable
data class PdfSpot(val marginId: String, val page: Int, val start: Int? = null, val end: Int? = null, val whole: Boolean = false, val note: List<Double>? = null)

/** The pages of one PDF: their text, and where each character of it sits. */
class PdfComments private constructor(private val document: PDDocument) : AutoCloseable {
    private val positions = mutableListOf<List<TextPosition?>>()
    val pages: List<PdfPageText>

    init {
        pages = (0 until document.numberOfPages).map { index ->
            val (text, places) = read(index)
            positions += places
            val page = document.getPage(index)
            val box = page.cropBox
            PdfPageText(text, box.lowerLeftX.toDouble(), box.lowerLeftY.toDouble(), box.width.toDouble(), box.height.toDouble(), page.rotation)
        }
    }

    /** The page's text with one entry of positions for each of its UTF-16 units (null for spaces and line ends). */
    private fun read(index: Int): Pair<String, List<TextPosition?>> {
        val text = StringBuilder()
        val places = mutableListOf<TextPosition?>()
        fun add(value: String, position: TextPosition?) {
            text.append(value)
            repeat(value.length) { places.add(position) }
        }
        val stripper = object : PDFTextStripper() {
            override fun writeString(string: String, textPositions: List<TextPosition>) {
                for (position in textPositions) add(position.unicode ?: "", position)
            }
            override fun writeWordSeparator() = add(" ", null)
            override fun writeLineSeparator() = add("\n", null)
            override fun writeParagraphEnd() = add("\n", null)
        }
        stripper.startPage = index + 1
        stripper.endPage = index + 1
        stripper.getText(document)
        return text.toString() to places
    }

    /**
     * Adds one highlight or note for each spot that has words, and saves a copy. The source file is never written.
     * Returns how many comments were added.
     */
    fun write(spots: List<PdfSpot>, words: Map<String, String>, author: String, destination: File): Int {
        var count = 0
        for (spot in spots) {
            val comment = words[spot.marginId]?.trim().orEmpty()
            if (comment.isEmpty() || spot.page !in pages.indices) continue
            val page = document.getPage(spot.page)
            val quads = if (spot.start != null && spot.end != null) lineQuads(spot.page, spot.start, spot.end) else emptyList()
            val annotation = if (quads.isNotEmpty()) {
                PDAnnotationTextMarkup(PDAnnotationTextMarkup.SUB_TYPE_HIGHLIGHT).also {
                    it.quadPoints = quads.flatMap { quad -> quad.toList() }.toFloatArray()
                    it.rectangle = bounds(quads)
                }
            } else {
                PDAnnotationText().also { it.rectangle = noteRect(page, spot.note) }
            }
            annotation.contents = comment
            (annotation as? PDAnnotationTextMarkup)?.titlePopup = author
            (annotation as? PDAnnotationText)?.titlePopup = author
            annotation.setModifiedDate(GregorianCalendar())
            annotation.color = PDColor(floatArrayOf(1f, 0.86f, 0.3f), PDDeviceRGB.INSTANCE)
            annotation.isPrinted = true
            // Readers that don't draw their own appearance still show the highlight.
            runCatching { annotation.constructAppearances(document) }
            page.annotations = page.annotations + annotation
            count++
        }
        document.save(destination)
        return count
    }

    /** One quadrilateral per line, in PDF order: top left, top right, bottom left, bottom right. */
    private fun lineQuads(page: Int, start: Int, end: Int): List<FloatArray> {
        val box = document.getPage(page).cropBox
        val characters = positions[page].subList(start.coerceAtLeast(0), end.coerceAtMost(positions[page].size)).filterNotNull()
        val lines = mutableListOf<MutableList<TextPosition>>()
        for (character in characters) {
            val line = lines.lastOrNull()
            if (line != null && kotlin.math.abs(line.last().yDirAdj - character.yDirAdj) < character.heightDir.coerceAtLeast(2f)) {
                line.add(character)
            } else {
                lines.add(mutableListOf(character))
            }
        }
        return lines.map { line ->
            val first = line.first().textMatrix
            val last = line.last()
            // The baseline's direction and the font's height, in the page's own space.
            val length = hypot(first.scaleX, first.shearY).coerceAtLeast(0.001f)
            val dx = first.scaleX / length
            val dy = first.shearY / length
            val size = hypot(first.shearX, first.scaleY)
            // PDFBox reports positions with the crop box's corner as the origin.
            val x0 = first.translateX + box.lowerLeftX
            val y0 = first.translateY + box.lowerLeftY
            val endX = last.textMatrix.translateX + box.lowerLeftX
            val endY = last.textMatrix.translateY + box.lowerLeftY
            val width = (endX - x0) * dx + (endY - y0) * dy + last.widthDirAdj
            val below = -0.22f * size
            val above = 0.8f * size
            fun point(along: Float, up: Float) = floatArrayOf(x0 + dx * along - dy * up, y0 + dy * along + dx * up)
            point(0f, above) + point(width, above) + point(0f, below) + point(width, below)
        }
    }

    private fun bounds(quads: List<FloatArray>): PDRectangle {
        val xs = quads.flatMap { quad -> quad.filterIndexed { i, _ -> i % 2 == 0 } }
        val ys = quads.flatMap { quad -> quad.filterIndexed { i, _ -> i % 2 == 1 } }
        return PDRectangle(xs.min(), ys.min(), xs.max() - xs.min(), ys.max() - ys.min())
    }

    private fun noteRect(page: PDPage, note: List<Double>?): PDRectangle =
        if (note != null && note.size == 4) PDRectangle(note[0].toFloat(), note[1].toFloat(), note[2].toFloat(), note[3].toFloat())
        else PDRectangle(page.cropBox.lowerLeftX + 18, page.cropBox.upperRightY - 42, 24f, 24f)

    override fun close() = document.close()

    companion object {
        /** Throws with a listener's words when the file is locked or isn't a PDF. */
        fun open(context: Context, file: File): PdfComments {
            PDFBoxResourceLoader.init(context)
            val document = try {
                PDDocument.load(file)
            } catch (error: com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException) {
                throw IllegalStateException("This PDF is locked, so comments can't be added to it.", error)
            } catch (error: Exception) {
                throw IllegalStateException("That file couldn't be opened as a PDF.", error)
            }
            if (document.isEncrypted) {
                if (!document.currentAccessPermission.canModifyAnnotations()) {
                    document.close()
                    throw IllegalStateException("This PDF is locked, so comments can't be added to it.")
                }
                document.isAllSecurityToBeRemoved = true
            }
            return PdfComments(document)
        }
    }
}
