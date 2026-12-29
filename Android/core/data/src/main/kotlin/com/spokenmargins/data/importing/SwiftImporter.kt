package com.spokenmargins.data.importing

import android.content.Context
import android.content.pm.ApplicationInfo
import com.spokenmargins.bridge.SwiftCore
import com.spokenmargins.bridge.SwiftCoreException
import com.spokenmargins.contracts.EpisodeChoice
import com.spokenmargins.contracts.ImportRequest
import com.spokenmargins.contracts.ImportResult
import com.spokenmargins.contracts.Importer
import com.spokenmargins.contracts.LinkList
import com.spokenmargins.contracts.CLUB_INVITE_NOT_HERE
import com.spokenmargins.contracts.Pasted
import com.spokenmargins.contracts.Show
import com.spokenmargins.contracts.StoreChanges
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.util.UUID

/** The real [Importer]: Swift decides what each thing is; this does the parts iPhone does with Apple's frameworks. */
class SwiftImporter internal constructor(
    private val context: Context,
    private val images: PageImages.Source = PageImages.android,
    private val recognizers: TextRecognizer.Source = TextRecognizer.Source(::Tesseract),
    private val pages: Pages,
) : Importer {
    constructor(context: Context) : this(context.applicationContext, pages = PageReader(context.applicationContext))

    private val opening = Mutex()
    private var opened = false

    /** The share sheet can import before any screen has opened the Library. */
    private suspend fun open() = opening.withLock {
        if (!opened) SwiftCore.open(context.filesDir, context.cacheDir)
        opened = true
    }

    override suspend fun classify(content: String): Pasted {
        val found = try {
            open()
            SwiftCore.call<ContentInput, Classified>("import.classify", ContentInput(content))
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            return Pasted.Unusable(FAILED)
        }
        return when (found.kind) {
            "link", "shareLink" -> Pasted.Link(found.url.orEmpty())
            "text" -> Pasted.Text(found.title.orEmpty(), found.body.orEmpty())
            // Clubs are only in debug builds.
            "clubInvite" ->
                if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) Pasted.ClubInvite(found.url.orEmpty())
                else Pasted.Unusable(CLUB_INVITE_NOT_HERE)
            else -> Pasted.Unusable(found.message.orEmpty())
        }
    }

    override suspend fun linkList(path: String): LinkList? {
        // A file that can't be looked at is imported as an ordinary file, which says what is wrong with it.
        val found = try {
            open()
            SwiftCore.call<FilePath, LinkListAnswer>("import.linkList", FilePath(path)).list
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            null
        } ?: return null
        return LinkList(
            found.title, found.entries.map { LinkList.Entry(it.url, it.title, it.follow) }, found.note, found.problem,
        )
    }

    override suspend fun import(request: ImportRequest): ImportResult = try {
        open()
        when (request) {
            is ImportRequest.Link -> finish(SwiftCore.call("import.link", LinkInput(request.url, request.audioURL)))
            is ImportRequest.PlainText -> finish(SwiftCore.call("import.text", TextInput(request.title, request.text)))
            is ImportRequest.File -> finish(
                SwiftCore.call("import.file", FileInput(request.path, request.displayName, request.mimeType)),
                request.displayName,
            )
        }
    } catch (error: CancellationException) {
        throw error
    } catch (error: UnreadablePdf) {
        ImportResult.Failed(error.message.orEmpty())
    } catch (error: UnreadablePage) {
        ImportResult.Failed(error.message.orEmpty())
    } catch (error: SwiftCoreException) {
        ImportResult.Failed(FAILED)
    } catch (error: IOException) {
        ImportResult.Failed("That didn't download. Check your connection and try again.")
    } catch (error: OutOfMemoryError) {
        ImportResult.Failed("This file is too large to add on this phone.")
    } catch (error: StackOverflowError) {
        ImportResult.Failed(FAILED)
    } catch (error: Exception) {
        // These run in a screen's scope, where anything uncaught ends the app.
        ImportResult.Failed(FAILED)
    }

    /** Carries out the step Swift asked for until there is an answer. */
    private suspend fun finish(outcome: Outcome, displayName: String? = null): ImportResult = when (outcome.status) {
        "added" -> ImportResult.Added(
            outcome.itemId!!, outcome.alreadyHere, outcome.title,
            outcome.showFeedURL?.let { Show(it, outcome.showTitle.orEmpty()) },
        ).also { StoreChanges.changed() }
        "packet" -> ImportResult.Packet(outcome.path ?: outcome.url!!)
        "choose" -> ImportResult.Choose(
            outcome.url!!,
            outcome.candidates.map { EpisodeChoice(it.audioURL, it.title, it.showTitle, it.publishedAt, it.durationMs, it.confidence) },
        )
        "page" -> page(outcome.url!!)
        "pdf" -> downloadedPdf(outcome.url!!)
        "pdfFile" -> pdf(File(outcome.path!!), displayName ?: File(outcome.path).name, sourceURL = null)
        "audio" -> audio(File(outcome.path!!), displayName ?: File(outcome.path).name)
        else -> ImportResult.Failed(outcome.message ?: FAILED)
    }

    private suspend fun page(url: String): ImportResult = when (val read = pages.read(url)) {
        is PageRead.Article -> finish(SwiftCore.call("import.page", read.capture))
        is PageRead.Chat -> finish(SwiftCore.call("import.sharedChat", read.chat))
        is PageRead.Pdf -> downloadedPdf(read.url)
    }

    private suspend fun downloadedPdf(url: String): ImportResult {
        val folder = File(context.cacheDir, "import-${UUID.randomUUID()}").apply { mkdirs() }
        return try {
            val name = url.substringBefore('?').substringBefore('#').trimEnd('/').substringAfterLast('/')
                .ifEmpty { "Shared PDF" }.let { if (it.endsWith(".pdf", ignoreCase = true)) it else "$it.pdf" }
            val file = PdfDownload().fetch(url, File(folder, "download.pdf"))
            pdf(file, name, sourceURL = url)
        } finally {
            folder.deleteRecursively()
        }
    }

    private suspend fun pdf(file: File, displayName: String, sourceURL: String?): ImportResult {
        val text = withContext(Dispatchers.IO) { PdfReader(context).read(file) }
        val words = withContext(Dispatchers.IO) { wordList() }
        val input = PdfInput(file.path, displayName, sourceURL, text, words?.path, text.drawsPicture)
        var outcome = SwiftCore.call<PdfInput, Outcome>("import.pdf", input)
        // A scan: Swift names the pages that are pictures, they are read here, and Swift makes the document.
        if (outcome.status == "ocr") {
            val recognized = withContext(Dispatchers.Default) { recognize(file, outcome.pages) }
            outcome = SwiftCore.call("import.pdf", input.copy(recognized = recognized))
        }
        if (outcome.floats.isNotEmpty() && !outcome.alreadyHere) {
            // Best effort: a picture is never a reason for an import to fail.
            withContext(Dispatchers.IO) { runCatching { PdfClips.save(file, outcome.itemId!!, outcome.floats) } }
        }
        return finish(outcome)
    }

    /** One page at a time, so a long scan's memory stays flat. A page that can't be read is left out. */
    private suspend fun recognize(file: File, scanned: List<Int>): Map<String, List<RecognizedLine>> {
        val read = mutableMapOf<String, List<RecognizedLine>>()
        images.open(file).use { drawn ->
            recognizers.open(context).use { recognizer ->
                for (index in scanned) {
                    currentCoroutineContext().ensureActive()
                    val page = drawn.page(index) ?: continue
                    recognizer.lines(page)?.let { read[index.toString()] = it }
                    page.recycle()
                }
            }
        }
        return read
    }

    /** The voice's word list as a file, for putting back spaces a PDF lost. */
    private fun wordList(): File? {
        val file = File(context.cacheDir, "importing-lexicon.tsv")
        if (file.length() > 0) return file
        return runCatching {
            val partial = File(context.cacheDir, "importing-lexicon.partial")
            context.assets.open("importing/lexicon.tsv").use { input -> partial.outputStream().use(input::copyTo) }
            file.takeIf { partial.renameTo(it) }
        }.getOrNull()
    }

    private suspend fun audio(file: File, displayName: String): ImportResult {
        val tags = withContext(Dispatchers.IO) { AudioTags.read(context, file) }
            ?: return ImportResult.Failed("This file has no audio that can be played.")
        val chapters = withContext(Dispatchers.IO) { AudioChapters.read(file, tags.durationMs) }
        return finish(
            SwiftCore.call(
                "import.audio", AudioInput(file.path, displayName, tags.title, tags.author, tags.durationMs, chapters),
            ),
        )
    }

    private companion object {
        const val FAILED = "Something went wrong. Try again."
    }
}
