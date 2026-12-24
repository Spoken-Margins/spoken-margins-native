package com.spokenmargins.data.importing

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import org.bytedeco.javacpp.BytePointer
import org.bytedeco.javacpp.IntPointer
import org.bytedeco.tesseract.TessBaseAPI
import org.bytedeco.tesseract.global.tesseract.RIL_TEXTLINE
import java.io.File
import java.io.IOException
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Draws PDF pages, one open file at a time. */
internal interface PageImages : AutoCloseable {
    /** Null when the page can't be drawn. */
    fun page(index: Int): Bitmap?

    fun interface Source {
        fun open(file: File): PageImages
    }

    companion object {
        /** iPhone draws a page at twice its size, its longer side at most 1800 pixels. */
        fun scale(width: Int, height: Int) = min(2f, 1800f / max(width, height))

        val android = Source { file ->
            val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            val renderer = try {
                PdfRenderer(descriptor)
            } catch (error: Exception) {
                descriptor.close()
                throw UnreadablePdf("The PDF could not be opened.")
            }
            object : PageImages {
                override fun page(index: Int): Bitmap? = runCatching {
                    renderer.openPage(index).use { page ->
                        val scale = scale(page.width, page.height)
                        val bitmap = Bitmap.createBitmap(
                            (page.width * scale).roundToInt().coerceAtLeast(1),
                            (page.height * scale).roundToInt().coerceAtLeast(1),
                            Bitmap.Config.ARGB_8888,
                        )
                        bitmap.eraseColor(Color.WHITE)
                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        bitmap
                    }
                }.getOrNull()

                override fun close() {
                    renderer.close()
                    descriptor.close()
                }
            }
        }
    }
}

/** Reads the words on a page's picture, on the phone. Nothing leaves it. */
internal interface TextRecognizer : AutoCloseable {
    /** Each line with where it sits, as fractions of the page with the origin at the bottom left. Null when it failed. */
    fun lines(page: Bitmap): List<RecognizedLine>?

    fun interface Source {
        fun open(context: Context): TextRecognizer
    }
}

/**
 * Tesseract, standing where iPhone uses Vision. English only: the model is packed with the app, so nothing is
 * downloaded and no usage is reported to anyone.
 */
internal class Tesseract(context: Context) : TextRecognizer {
    private val api = TessBaseAPI()

    init {
        val folder = File(context.noBackupFilesDir, "tessdata")
        val model = File(folder, "eng.traineddata")
        if (model.length() == 0L) {
            folder.mkdirs()
            val partial = File(folder, "eng.partial")
            context.assets.open("importing/eng.traineddata").use { input -> partial.outputStream().use(input::copyTo) }
            if (!partial.renameTo(model)) throw IOException("The text reader could not be set up.")
        }
        if (api.Init(folder.path, "eng") != 0) throw IOException("The text reader could not be set up.")
    }

    override fun lines(page: Bitmap): List<RecognizedLine>? {
        val width = page.width
        val height = page.height
        val pixels = IntArray(width * height)
        page.getPixels(pixels, 0, width, 0, 0, width, height)
        val gray = ByteArray(pixels.size) { index ->
            val color = pixels[index]
            ((Color.red(color) * 299 + Color.green(color) * 587 + Color.blue(color) * 114) / 1000).toByte()
        }
        BytePointer(gray.size.toLong()).use { image ->
            image.put(gray, 0, gray.size)
            api.SetImage(image, width, height, 1, width)
            api.SetSourceResolution(144)
            if (api.Recognize(null) != 0) return null
            val result = mutableListOf<RecognizedLine>()
            val words = api.GetIterator() ?: return result
            try {
                do {
                    val pointer = words.GetUTF8Text(RIL_TEXTLINE) ?: continue
                    val text = pointer.use { it.getString(Charsets.UTF_8) }.trim()
                    val box = IntArray(4)
                    IntPointer(4L).use { edges ->
                        if (words.BoundingBox(
                                RIL_TEXTLINE, edges.getPointer(0L), edges.getPointer(1L), edges.getPointer(2L), edges.getPointer(3L),
                            )
                        ) {
                            for (i in box.indices) box[i] = edges.get(i.toLong())
                        }
                    }
                    val left = box[0]
                    val top = box[1]
                    val right = box[2]
                    val bottom = box[3]
                    if (text.isNotEmpty() && right > left && bottom > top) {
                        result += RecognizedLine(
                            text,
                            x = left.toDouble() / width, y = 1 - bottom.toDouble() / height,
                            width = (right - left).toDouble() / width, height = (bottom - top).toDouble() / height,
                        )
                    }
                } while (words.Next(RIL_TEXTLINE))
            } finally {
                words.close()
                api.Clear()
            }
            return result
        }
    }

    override fun close() {
        api.End()
        api.close()
    }
}
