package com.spokenmargins.contracts

/** What a listener handed the app: a share, a paste, a picked file. */
sealed interface ImportRequest {
    /** [audioURL] is the episode the listener picked after [ImportResult.Choose]. */
    data class Link(val url: String, val audioURL: String? = null) : ImportRequest
    data class PlainText(val title: String?, val text: String) : ImportRequest

    /** [path] is a private copy; a content URI is copied before this is made. */
    data class File(val path: String, val displayName: String, val mimeType: String?) : ImportRequest
}

sealed interface ImportResult {
    data class Added(
        val itemId: String,
        val alreadyHere: Boolean = false,
        val title: String? = null,
        /** Set when the episode's show can be followed. */
        val show: Show? = null,
    ) : ImportResult

    /** A `.spokenmargins` file or share link: open the arrival screen instead. [path] is the file's path or the link. */
    data class Packet(val path: String) : ImportResult

    /** The link is a show or a feed: offer to follow it. */
    data class Feed(val url: String, val title: String) : ImportResult

    /** More than one episode matches the link. Nothing was added; import the link again with the chosen one. */
    data class Choose(val url: String, val episodes: List<EpisodeChoice>) : ImportResult

    /** [message] is a plain sentence for the listener. */
    data class Failed(val message: String) : ImportResult
}

data class Show(val feedURL: String, val title: String)

data class EpisodeChoice(
    val audioURL: String,
    val title: String,
    val showTitle: String? = null,
    val publishedAt: String? = null,
    val durationMs: Long? = null,
    /** 0 to 1. */
    val confidence: Double = 0.0,
)

/** What pasted words are. */
sealed interface Pasted {
    data class Link(val url: String) : Pasted
    data class Text(val title: String, val body: String) : Pasted
    data class Unusable(val message: String) : Pasted
    /** A book club invite: it opens Join and is never imported. */
    data class ClubInvite(val link: String) : Pasted
}

/** A file that lists links to add, in order. [problem] is set when it says it is one but can't be read. */
data class LinkList(
    val title: String?, val entries: List<Entry>, val note: String? = null, val problem: String? = null,
) {
    /** [follow] marks a show to suggest following rather than an item to add. */
    data class Entry(val url: String, val title: String? = null, val follow: Boolean = false)
}

interface Importer {
    suspend fun import(request: ImportRequest): ImportResult

    /** The link list in the file at [path], or null when it is some other file. */
    suspend fun linkList(path: String): LinkList? = null

    /** iPhone's Paste rules: a lone link (with a short note or not) is a link, anything else is text to read. */
    suspend fun classify(content: String): Pasted {
        val text = content.trim()
        return when {
            text.isEmpty() -> Pasted.Unusable("The clipboard is empty. Copy a link or some text first.")
            text.startsWith("https://") && text.none(Char::isWhitespace) -> Pasted.Link(text)
            else -> Pasted.Text(text.lineSequence().first().take(60), text)
        }
    }
}

/** The Application implements this, so the share sheet's screen can import without the app being open. */
interface ImportHost {
    val importer: Importer
}
