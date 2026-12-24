package com.spokenmargins.data.importing

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import com.spokenmargins.bridge.SwiftCore
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Base64
import kotlin.math.max

/**
 * iPhone's `PDFClipRenderer`: the pictures of a PDF's tables and figures, cut at import. A clip that can't be drawn is
 * left out and its row stays text.
 */
internal object PdfClips {
    suspend fun save(file: File, itemId: String, regions: List<PageRegion>) {
        val clips = mutableMapOf<String, String>()
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
            PdfRenderer(descriptor).use { renderer ->
                for ((index, onPage) in regions.groupBy { it.pageIndex }) {
                    if (index !in 0 until renderer.pageCount) continue
                    val picture = renderer.openPage(index).use { page ->
                        val scale = SwiftCore.call<PageSize, Scale>(
                            "import.pdfPageScale", PageSize(page.width.toDouble(), page.height.toDouble()),
                        ).scale
                        val bitmap = Bitmap.createBitmap(
                            max(1, (page.width * scale).toInt()), max(1, (page.height * scale).toInt()), Bitmap.Config.ARGB_8888,
                        )
                        // On white, so a page with no background isn't black in a JPEG.
                        bitmap.eraseColor(Color.WHITE)
                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        bitmap
                    }
                    for (region in onPage) cut(picture, region)?.let { clips[region.id] = it }
                    picture.recycle()
                }
            }
        }
        if (clips.isNotEmpty()) SwiftCore.call<ClipsInput, Unit>("import.pdfClips", ClipsInput(itemId, clips))
    }

    private suspend fun cut(picture: Bitmap, region: PageRegion): String? {
        val crop = SwiftCore.call<CropInput, CropReply>(
            "import.pdfCrop", CropInput(region.x, region.y, region.width, region.height, picture.width, picture.height),
        )
        val x = crop.x ?: return null
        val y = crop.y ?: return null
        val output = Bitmap.createBitmap(crop.outputWidth ?: return null, crop.outputHeight ?: return null, Bitmap.Config.ARGB_8888)
        val source = android.graphics.Rect(x, y, x + (crop.width ?: return null), y + (crop.height ?: return null))
        Canvas(output).drawBitmap(picture, source, android.graphics.Rect(0, 0, output.width, output.height), null)
        val bytes = ByteArrayOutputStream()
        output.compress(Bitmap.CompressFormat.JPEG, 80, bytes)
        output.recycle()
        return Base64.getEncoder().encodeToString(bytes.toByteArray())
    }
}
