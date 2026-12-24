package com.spokenmargins.data.importing

import android.content.Context
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebView
import com.spokenmargins.bridge.SwiftCore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import java.io.File

/** The web view's handling, driven through its client. A real page needs a phone. */
@RunWith(RobolectricTestRunner::class)
class PageReaderWebViewTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    @Before fun open() {
        assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())
        runBlocking { SwiftCore.open(context.filesDir, context.cacheDir) }
    }

    private class Load(val view: WebView, val scripts: List<String>, val result: Deferred<Result<PageRead>>)

    /** Starts a read and runs the main thread until the page is loading. */
    private fun load(
        canGuard: Boolean = true,
        url: String = "https://example.com/essay",
    ): Load {
        var view: WebView? = null
        val scripts = mutableListOf<String>()
        val reader = PageReader(
            context,
            views = { WebView(it).also { made -> view = made } },
            beforePage = { _, script, _ -> scripts.add(script); canGuard },
        )
        // Its own scope: a failed assertion must not wait for a read that never ends.
        val result = CoroutineScope(Dispatchers.Default).async { runCatching { reader.read(url) } }
        val deadline = System.currentTimeMillis() + 10_000
        while (!result.isCompleted && view?.let { shadowOf(it).lastLoadedUrl } == null) {
            check(System.currentTimeMillis() < deadline) { "the page never loaded" }
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        return Load(view!!, scripts, result)
    }

    private suspend fun Load.failure(): String {
        val deadline = System.currentTimeMillis() + 10_000
        while (!result.isCompleted) {
            check(System.currentTimeMillis() < deadline) { "the read never ended" }
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        val error = result.await().exceptionOrNull()
        assertTrue("$error", error is UnreadablePage)
        return error!!.message!!
    }

    private fun Load.rendererDies(): Boolean {
        val gone = object : RenderProcessGoneDetail() {
            override fun didCrash() = true
            override fun rendererPriorityAtExit() = 0
        }
        return shadowOf(view).webViewClient.onRenderProcessGone(view, gone)
    }

    @Test fun aDeadRendererFailsTheImportAndNotTheApp() = runBlocking {
        val load = load()
        assertTrue("unhandled, Android ends the app", load.rendererDies())
        assertEquals("This page was too heavy to read on this phone.", load.failure())
    }

    @Test fun aChatPageThatAnswersNothingIsASentence() = runBlocking {
        val load = load(url = "https://chatgpt.com/share/6f9c1e2a-3b4d-4c5e-8f90-1a2b3c4d5e6f")
        shadowOf(load.view).webViewClient.onPageFinished(load.view, "https://chatgpt.com/")
        val deadline = System.currentTimeMillis() + 10_000
        while (shadowOf(load.view).lastEvaluatedJavascriptCallback == null) {
            check(System.currentTimeMillis() < deadline) { "the page was never read" }
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        shadowOf(load.view).lastEvaluatedJavascriptCallback.onReceiveValue("null")
        assertEquals("No readable chat was found on this page.", load.failure())
    }

    @Test fun socketsAreTakenAwayBeforeThePageRuns() = runBlocking {
        val load = load()
        assertTrue(load.scripts.any { "\"WebSocket\"" in it && "RTCPeerConnection" in it && "serviceWorker" in it })
        load.rendererDies()
        load.failure()
        Unit
    }

    @Test fun aWebViewThatCannotGuardThePageDoesNotLoadIt() = runBlocking {
        val load = load(canGuard = false)
        assertNull(shadowOf(load.view).lastLoadedUrl)
        assertTrue("Update Android System WebView" in load.failure())
    }

    @Test fun cookiesDoNotOutliveTheRead() = runBlocking {
        val load = load()
        CookieManager.getInstance().setCookie("https://example.com/", "reader=1")
        assertNotNull(CookieManager.getInstance().getCookie("https://example.com/"))
        load.rendererDies()
        load.failure()
        assertNull(CookieManager.getInstance().getCookie("https://example.com/"))
    }
}
