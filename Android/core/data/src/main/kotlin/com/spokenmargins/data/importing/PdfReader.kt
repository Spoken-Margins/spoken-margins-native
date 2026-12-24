package com.spokenmargins.data.importing

import android.content.Context
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.graphics.form.PDFormXObject
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageXYZDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineNode
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import java.io.File
import java.io.IOException
import java.io.Writer
import java.text.Normalizer
import java.time.Instant
import java.time.temporal.ChronoUnit
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** A PDF that can't be read, in a sentence for the listener. */
class UnreadablePdf(message: String) : Exception(message)

/** Reads a PDF's lines, type sizes and outline, which is what iPhone takes from PDFKit. It decides nothing. */
class PdfReader(context: Context) {
    private val app = context.applicationContext

    fun read(file: File): PdfText {
        PDFBoxResourceLoader.init(app)
        val document = try {
            PDDocument.load(file, MemoryUsageSetting.setupMixed(32L * 1024 * 1024))
        } catch (_: InvalidPasswordException) {
            throw UnreadablePdf("This PDF has a password. Remove the password, save it, and add it again.")
        } catch (_: IOException) {
            throw UnreadablePdf("The PDF could not be opened.")
        }
        return try {
            document.use { pdf ->
                val info = pdf.documentInformation
                val lines = Lines().read(pdf)
                PdfText(
                    pages = lines,
                    drawsPicture = lines.mapIndexed { index, page -> page.isShort() && runCatching { drawsPicture(pdf.getPage(index)) }.getOrDefault(false) },
                    outline = runCatching { outline(pdf) }.getOrDefault(emptyList()),
                    title = info.title,
                    author = info.author,
                    created = info.creationDate?.let { Instant.ofEpochMilli(it.timeInMillis).truncatedTo(ChronoUnit.SECONDS).toString() },
                )
            }
        } catch (_: IOException) {
            // A damaged page, found while reading; not a download that failed.
            throw UnreadablePdf("The PDF could not be opened.")
        } catch (_: RuntimeException) {
            throw UnreadablePdf("The PDF could not be opened.")
        }
    }

    /** Too few letters to be a page of words; Swift makes the same count before it calls a page a picture. */
    private fun PdfPageText.isShort() = lines.sumOf { line -> line.text.count { !it.isWhitespace() } } < 200

    /** Whether a page draws an image, in its own resources or in a form it draws, a few forms deep. */
    private fun drawsPicture(page: PDPage): Boolean = draws(page.resources, 0)

    private fun draws(resources: PDResources?, depth: Int): Boolean {
        if (resources == null || depth > 3) return false
        return resources.xObjectNames.any { name ->
            resources.isImageXObject(name) || (resources.getXObject(name) as? PDFormXObject)?.let { draws(it.resources, depth + 1) } == true
        }
    }

    private fun outline(pdf: PDDocument): List<PdfOutline> {
        val result = mutableListOf<PdfOutline>()
        val seen = mutableSetOf<Any>()
        fun walk(node: PDOutlineNode, level: Int) {
            var item = node.firstChild
            // A damaged outline can loop; each entry is read once.
            while (item != null && seen.add(item.cosObject) && result.size < 2_000) {
                val page = runCatching { item.findDestinationPage(pdf) }.getOrNull()
                val title = item.title
                if (page != null && !title.isNullOrBlank()) {
                    val point = runCatching { item.destination as? PDPageXYZDestination }.getOrNull()
                    result += PdfOutline(
                        title, level, pdf.pages.indexOf(page),
                        x = point?.left?.takeIf { it >= 0 }?.toDouble(), y = point?.top?.takeIf { it >= 0 }?.toDouble(),
                    )
                }
                walk(item, level + 1)
                item = item.nextSibling
            }
        }
        pdf.documentCatalog.documentOutline?.let { walk(it, 1) }
        return result
    }

    private class Lines : PDFTextStripper() {
        private val pages = mutableMapOf<COSDictionary, PdfPageText>()
        private var lines = mutableListOf<PdfLine>()
        private var crop = PDRectangle()
        private val text = StringBuilder()
        private val runs = mutableListOf<PdfRun>()
        private var left = 0f
        private var bottom = 0f
        private var right = 0f
        private var top = 0f

        fun read(document: PDDocument): List<PdfPageText> {
            writeText(document, NoWriter)
            // The stripper passes over a page with nothing drawn on it. It still has a number, which the outline,
            // the pictures and a scan's page reading count by.
            return document.pages.map { page ->
                pages[page.cosObject] ?: PdfPageText(page.mediaBox.rect(), page.cropBox.rect(), page.rotation, emptyList())
            }
        }

        override fun startPage(page: PDPage) {
            lines = mutableListOf()
            crop = page.cropBox
        }

        override fun endPage(page: PDPage) {
            endLine()
            pages[page.cosObject] = PdfPageText(page.mediaBox.rect(), page.cropBox.rect(), page.rotation, lines)
        }

        private fun PDRectangle.rect() = PdfRect(lowerLeftX.toDouble(), lowerLeftY.toDouble(), width.toDouble(), height.toDouble())

        override fun writeString(string: String, positions: MutableList<TextPosition>) {
            for (position in positions) add(position)
        }

        override fun writeWordSeparator() {
            val last = runs.lastOrNull() ?: return
            text.append(' ')
            runs[runs.lastIndex] = last.copy(length = last.length + 1)
        }

        override fun writeLineSeparator() = endLine()
        override fun writeParagraphSeparator() = endLine()
        override fun writeParagraphEnd() = endLine()

        private fun add(position: TextPosition) {
            val glyph = position.unicode ?: return
            // A ligature is one glyph ("ﬁ"); the words are what is read aloud.
            val letters = if (glyph.any { it in '\uFB00'..'\uFB06' }) Normalizer.normalize(glyph, Normalizer.Form.NFKC) else glyph
            if (letters.isEmpty()) return
            val size = position.fontSizeInPt.takeIf { it > 0f } ?: position.heightDir
            // PDFBox measures from the crop box's corner; the rules want page coordinates.
            val x = position.textMatrix.translateX + crop.lowerLeftX
            val y = position.textMatrix.translateY + crop.lowerLeftY
            val advance = abs(position.widthDirAdj)
            val below = size * 0.22f
            val above = size * 0.78f
            val direction = position.dir.roundToInt()
            val box = when (direction) {
                90 -> floatArrayOf(x - above, y, x + below, y + advance)
                180 -> floatArrayOf(x - advance, y - above, x, y + below)
                270 -> floatArrayOf(x - below, y - advance, x + above, y)
                else -> floatArrayOf(x, y - below, x + advance, y + above)
            }
            if (text.isEmpty()) {
                left = box[0]; bottom = box[1]; right = box[2]; top = box[3]
            } else {
                left = min(left, box[0]); bottom = min(bottom, box[1]); right = max(right, box[2]); top = max(top, box[3])
            }
            text.append(letters)
            val font = position.font
            val descriptor = font?.fontDescriptor
            val bold = descriptor?.isForceBold == true || (descriptor?.fontWeight ?: 0f) >= 600f ||
                font?.name?.contains("bold", ignoreCase = true) == true
            val run = PdfRun(letters.length, tenth(size), bold, tenth(if (direction == 90 || direction == 270) x else y))
            val last = runs.lastOrNull()
            if (last != null && last.size == run.size && last.bold == run.bold && last.baseline == run.baseline) {
                runs[runs.lastIndex] = last.copy(length = last.length + run.length)
            } else {
                runs += run
            }
        }

        private fun tenth(value: Float) = (value * 10f).roundToInt() / 10.0

        private fun endLine() {
            if (text.isNotEmpty()) {
                lines += PdfLine(
                    text.toString(),
                    PdfRect(left.toDouble(), bottom.toDouble(), (right - left).toDouble(), (top - bottom).toDouble()),
                    runs.toList(),
                )
            }
            text.clear()
            runs.clear()
        }
    }

    private object NoWriter : Writer() {
        override fun write(buffer: CharArray, offset: Int, length: Int) = Unit
        override fun flush() = Unit
        override fun close() = Unit
    }
}
