package com.spokenmargins.data.importing

import kotlinx.serialization.Serializable

// The shapes Android/bridge/Sources/AndroidCore/Handlers/ImportHandlers.swift takes and gives.

@Serializable
internal data class Outcome(
    val status: String,
    val itemId: String? = null,
    val title: String? = null,
    val alreadyHere: Boolean = false,
    val path: String? = null,
    val url: String? = null,
    val message: String? = null,
    val showFeedURL: String? = null,
    val showTitle: String? = null,
    val candidates: List<CandidateReply> = emptyList(),
    val floats: List<PageRegion> = emptyList(),
    /** The pages of a scanned PDF to draw and read. */
    val pages: List<Int> = emptyList(),
)

@Serializable
data class RecognizedLine(val text: String, val x: Double, val y: Double, val width: Double, val height: Double)

@Serializable
internal data class CandidateReply(
    val audioURL: String, val title: String, val showTitle: String? = null, val publishedAt: String? = null,
    val durationMs: Long? = null, val confidence: Double = 0.0,
)

/** A table or figure of a PDF, as fractions of its page with the origin at the bottom left. */
@Serializable
data class PageRegion(val id: String, val pageIndex: Int, val x: Double, val y: Double, val width: Double, val height: Double)

@Serializable internal data class LinkInput(val url: String, val audioURL: String? = null)
@Serializable internal data class TextInput(val title: String?, val text: String)
@Serializable internal data class FileInput(val path: String, val displayName: String, val mimeType: String?)
@Serializable internal data class ContentInput(val content: String)
@Serializable internal data class Classified(
    val kind: String, val url: String? = null, val title: String? = null, val body: String? = null, val message: String? = null,
)

@Serializable internal data class PageAddress(val url: String)
@Serializable internal data class PageSetup(
    val kind: String, val userAgent: String? = null, val startScript: String? = null, val readScript: String? = null,
)
@Serializable internal data class Navigation(val requested: String, val urls: List<String>)
@Serializable internal data class Refused(val message: String? = null)
@Serializable internal data class SharedChat(val kind: String, val url: String, val source: String, val title: String? = null)

/** What the page reader got from an article. */
@Serializable
internal data class PageCapture(
    val requestedURL: String, val url: String, val title: String, val author: String? = null,
    val publishedAt: String? = null, val text: String, val imageURL: String? = null,
)

@Serializable internal data class FilePath(val path: String)
@Serializable internal data class LinkListAnswer(val list: LinkListReply? = null)
@Serializable internal data class LinkListReply(
    val title: String? = null, val entries: List<Entry> = emptyList(), val note: String? = null, val problem: String? = null,
) {
    @Serializable data class Entry(val url: String, val title: String? = null, val follow: Boolean = false)
}

@Serializable internal data class AudioChapter(val title: String, val startMs: Long, val endMs: Long)
@Serializable internal data class AudioInput(
    val path: String, val displayName: String, val title: String?, val author: String?, val durationMs: Long,
    val chapters: List<AudioChapter> = emptyList(),
)

@Serializable internal data class PageSize(val width: Double, val height: Double)
@Serializable internal data class Scale(val scale: Double)
@Serializable internal data class CropInput(
    val x: Double, val y: Double, val width: Double, val height: Double, val pageWidth: Int, val pageHeight: Int,
)
@Serializable internal data class CropReply(
    val x: Int? = null, val y: Int? = null, val width: Int? = null, val height: Int? = null,
    val outputWidth: Int? = null, val outputHeight: Int? = null,
)
/** JPEGs by float id, base64 as Swift's `Data` decodes. */
@Serializable internal data class ClipsInput(val itemId: String, val clips: Map<String, String>)
