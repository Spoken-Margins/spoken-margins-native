package com.spokenmargins.contracts

/** What a listener handed the app: a share, a paste, a picked file. */
sealed interface ImportRequest {
    data class Link(val url: String) : ImportRequest
    data class PlainText(val title: String?, val text: String) : ImportRequest

    /** [path] is a private copy; a content URI is copied before this is made. */
    data class File(val path: String, val displayName: String, val mimeType: String?) : ImportRequest
}

sealed interface ImportResult {
    data class Added(val itemId: String, val alreadyHere: Boolean = false) : ImportResult

    /** A `.spokenmargins` file or share link: open the arrival screen instead. */
    data class Packet(val path: String) : ImportResult

    /** The link is a show or a feed: offer to follow it. */
    data class Feed(val url: String, val title: String) : ImportResult

    /** [message] is a plain sentence for the listener. */
    data class Failed(val message: String) : ImportResult
}

interface Importer {
    suspend fun import(request: ImportRequest): ImportResult
}
