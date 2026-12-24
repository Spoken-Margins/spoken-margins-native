package com.spokenmargins.data.importing

import kotlinx.serialization.Serializable

// What Swift's PDFDocumentInput decodes. Points, origin at the bottom left of the page.

@Serializable data class PdfRect(val x: Double, val y: Double, val width: Double, val height: Double)

/** Characters in one size and weight on one baseline; [length] counts UTF-16 units. */
@Serializable data class PdfRun(val length: Int, val size: Double, val bold: Boolean, val baseline: Double)

@Serializable data class PdfLine(val text: String, val bounds: PdfRect?, val runs: List<PdfRun>)

@Serializable data class PdfPageText(val mediaBox: PdfRect, val cropBox: PdfRect, val rotation: Int, val lines: List<PdfLine>)

@Serializable data class PdfOutline(val title: String, val level: Int, val pageIndex: Int, val x: Double? = null, val y: Double? = null)

@Serializable
data class PdfText(
    val pages: List<PdfPageText>,
    val outline: List<PdfOutline> = emptyList(),
    val title: String? = null,
    val author: String? = null,
    val created: String? = null,
    /** Which pages draw a picture; Swift takes it beside the document. */
    @kotlinx.serialization.Transient val drawsPicture: List<Boolean> = emptyList(),
)

@Serializable
internal data class PdfInput(
    val path: String, val displayName: String, val sourceURL: String?, val document: PdfText, val wordListPath: String?,
    val drawsPicture: List<Boolean> = emptyList(),
    val recognized: Map<String, List<RecognizedLine>>? = null,
)
