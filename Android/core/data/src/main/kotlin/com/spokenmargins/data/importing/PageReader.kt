package com.spokenmargins.data.importing

import android.annotation.SuppressLint
import android.content.Context
import android.net.http.SslError
import android.webkit.SslErrorHandler
import android.webkit.WebStorage
import android.webkit.RenderProcessGoneDetail
import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import com.spokenmargins.bridge.SwiftCore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.ByteArrayInputStream
import kotlin.coroutines.resume

/** A page that couldn't be read, in a sentence for the listener. */
class UnreadablePage(message: String) : Exception(message)

/** What loading a page came to. */
internal sealed interface PageRead {
    data class Article(val capture: PageCapture) : PageRead
    data class Chat(val chat: SharedChat) : PageRead
    /** The address answered with a PDF rather than a page. */
    data class Pdf(val url: String) : PageRead
}

internal fun interface Pages {
    suspend fun read(url: String): PageRead
}

/**
 * iPhone's `AppOwnedReadablePageExtractor` on an Android web view: only the page itself loads (no images, styles,
 * remote scripts or fetches), then the app's bundled capture script reads it.
 */
internal class PageReader(
    context: Context,
    private val views: (Context) -> WebView = ::WebView,
    /** Adds a script that runs before the page's own; false when this WebView can't. */
    private val beforePage: (WebView, String, Set<String>) -> Boolean = ::addDocumentStartScript,
) : Pages {
    private val app = context.applicationContext
    private val oneAtATime = Mutex()
    private val script by lazy { asset("importing/browserTextCapture.js") }
    private val fallback by lazy { asset("importing/pageFallback.js") }
    private val pageImage by lazy { asset("importing/pageImage.js") }
    private val guard by lazy { asset("importing/pageGuard.js") }

    private fun asset(name: String) = app.assets.open(name).bufferedReader().use { it.readText() }

    override suspend fun read(url: String): PageRead = oneAtATime.withLock {
        val setup = SwiftCore.call<PageAddress, PageSetup>("import.pageSetup", PageAddress(url))
        val capture = withContext(Dispatchers.IO) { script to fallback }
        val guardScript = withContext(Dispatchers.IO) { guard }
        withContext(Dispatchers.Main) {
            val view = views(app)
            try {
                withTimeout(TIME_LIMIT_MS) { load(view, url, setup, capture.first, capture.second, guardScript) }
            } catch (_: TimeoutCancellationException) {
                throw UnreadablePage("The page took too long to load. Try again.")
            } finally {
                view.stopLoading()
                view.destroy()
                forget()
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private suspend fun load(
        view: WebView, url: String, setup: PageSetup, script: String, fallback: String, guardScript: String,
    ): PageRead {
        // Inline scripts run, as on iPhone; nothing they ask for is fetched.
        view.settings.javaScriptEnabled = true
        view.settings.domStorageEnabled = setup.kind == "claude"
        view.settings.cacheMode = WebSettings.LOAD_NO_CACHE
        view.settings.blockNetworkImage = setup.kind != "claude"
        view.settings.allowFileAccess = false
        view.settings.allowContentAccess = false
        setup.userAgent?.let { view.settings.userAgentString = it }
        // A size, so a page that lays itself out by width has one.
        view.layout(0, 0, 1080, 2000)
        // Refusing is better than reading a page that could reach anywhere it liked.
        var guarded = beforePage(view, guardScript, setOf("*"))
        setup.startScript?.let { guarded = guarded && beforePage(view, it, setOf("https://claude.ai", "https://www.claude.ai")) }
        if (!guarded) throw UnreadablePage("Update Android System WebView to add web pages.")
        val finished = CompletableDeferred<PageRead.Pdf?>()
        val visited = mutableListOf<String>()
        fun fail(message: String) = finished.completeExceptionally(UnreadablePage(message))
        view.setDownloadListener { address, _, _, type, _ ->
            if (type == "application/pdf") finished.complete(PageRead.Pdf(address))
            else fail("No readable article text was found.")
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (!request.isForMainFrame) return false
                visited += request.url.toString()
                val refused = runCatching {
                    runBlocking { SwiftCore.call<Navigation, Refused>("import.navigation", Navigation(url, visited.toList())) }.message
                }.getOrElse { "The page couldn't be loaded." }
                refused?.let { fail(it) }
                return refused != null
            }

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                if (request.isForMainFrame || (setup.kind == "claude" && allowedForClaude(request.url.toString()))) return null
                return WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)))
            }

            override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
                // A sign-in wall or missing page still renders text, which would be read as the article.
                if (request.isForMainFrame) fail(httpFailure(response.statusCode))
            }

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) fail("The page couldn't be loaded. Check your connection and try again.")
            }

            override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
                handler.cancel()
                fail("This link couldn't be opened securely (over https).")
            }

            /** Unhandled, Android ends the whole app when the page's renderer dies. */
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                fail("This page was too heavy to read on this phone.")
                return true
            }

            override fun onPageFinished(view: WebView, address: String) {
                finished.complete(null)
            }
        }
        view.loadUrl(url)
        finished.await()?.let { return it }
        return when (setup.kind) {
            "claude" -> claudeChat(view, url, setup.readScript.orEmpty())
            "chatgpt" -> chatGptChat(view, url)
            else -> PageRead.Article(article(view, url, script, fallback))
        }
    }

    private suspend fun WebView.run(javascript: String): JsonElement = suspendCancellableCoroutine { waiting ->
        evaluateJavascript(javascript) { waiting.resume(Json.parseToJsonElement(it ?: "null")) }
    }

    private suspend fun article(view: WebView, requested: String, script: String, fallback: String): PageCapture {
        view.run("$script;null")
        val payload = view.run(
            "(function(){try{return globalThis.SpokenMarginsBrowserTextCapture.captureReadablePage(document);}" +
                "catch(error){return (function(){$fallback})();}})()",
        )
        val captured = capture(requested, payload) ?: throw UnreadablePage("No readable article text was found.")
        val image = view.run("(function(){${withContext(Dispatchers.IO) { pageImage }}})()")
        return captured.copy(imageURL = (image as? JsonPrimitive)?.contentOrNull?.takeIf { it.startsWith("https://") })
    }

    private suspend fun claudeChat(view: WebView, url: String, readScript: String): PageRead {
        // The page's scripts are still fetching the chat when it finishes loading.
        repeat(80) {
            val snapshot = view.run("(function(){$readScript})()")
            if (snapshot != JsonNull) {
                return PageRead.Chat(SharedChat("claude", url, snapshot.jsonPrimitive.content))
            }
            delay(250)
        }
        throw UnreadablePage("Claude's shared page did not deliver the chat. Open the link in your browser to check that it still works.")
    }

    private suspend fun chatGptChat(view: WebView, url: String): PageRead {
        val data = view.run(
            "({title: document.title, scripts: Array.from(document.scripts).map(s => s.textContent || '')" +
                ".filter(t => t.includes('streamController.enqueue')).join('\\n')})",
        ) as? JsonObject ?: throw UnreadablePage("No readable chat was found on this page.")
        return PageRead.Chat(SharedChat("chatgpt", url, data.text("scripts").orEmpty(), data.text("title")))
    }

    /** iPhone reads each page with a store that keeps nothing; only page reading uses a web view here. */
    private fun forget() {
        CookieManager.getInstance().run {
            removeAllCookies(null)
            flush()
        }
        WebStorage.getInstance().deleteAllData()
    }

    companion object {
        private const val TIME_LIMIT_MS = 45_000L

        private fun allowedForClaude(url: String) = !url.startsWith("https://claude.ai/api/event_logging") &&
            listOf("https://claude.ai/", "https://assets-proxy.anthropic.com/", "https://s-cdn.anthropic.com/").any(url::startsWith)

        @SuppressLint("RequiresFeature")
        private fun addDocumentStartScript(view: WebView, script: String, origins: Set<String>): Boolean {
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return false
            WebViewCompat.addDocumentStartJavaScript(view, script, origins)
            return true
        }

        fun httpFailure(status: Int) = when (status) {
            404, 410 -> "This page is no longer there."
            else -> "The site answered with HTTP $status instead of the article."
        }

        private fun JsonObject.text(name: String) = get(name)?.takeIf { it != JsonNull }?.jsonPrimitive?.contentOrNull

        /** The capture script's payload, or null when it found no text. */
        fun capture(requested: String, payload: JsonElement): PageCapture? {
            val fields = payload as? JsonObject ?: return null
            val source = fields["source"] as? JsonObject ?: return null
            val text = fields.text("text")?.takeIf { it.isNotBlank() } ?: return null
            return PageCapture(
                requestedURL = requested,
                url = source.text("url") ?: requested,
                title = source.text("title").orEmpty(),
                author = source.text("author"),
                publishedAt = source.text("publishedAt"),
                text = text,
            )
        }
    }
}
