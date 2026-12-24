package com.spokenmargins.core.voices

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.net.InetSocketAddress
import java.security.MessageDigest

class VoiceStoreTest {
    @get:Rule val folder = TemporaryFolder()

    private val model = ByteArray(3_000_000) { (it * 31).toByte() }
    private val ranges = mutableListOf<String?>()
    private var honourRanges = true
    private var serve: ByteArray = model
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/model") { exchange ->
            val range = exchange.requestHeaders.getFirst("Range")
            ranges += range
            val from = if (honourRanges) range?.removePrefix("bytes=")?.removeSuffix("-")?.toInt() ?: 0 else 0
            if (from > 0) exchange.responseHeaders.add("Content-Range", "bytes $from-${serve.size - 1}/${serve.size}")
            val body = serve.copyOfRange(from, serve.size)
            exchange.sendResponseHeaders(if (from > 0) 206 else 200, body.size.toLong())
            exchange.responseBody.use { it.write(body) }
        }
        start()
    }

    @After fun stop() = server.stop(0)

    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private val url get() = "http://127.0.0.1:${server.address.port}"

    private fun voice(version: String = "1", path: String = "onnx/model.onnx", sources: List<String> = listOf("$url/model")) =
        SpeechRules.CatalogVoice(
            "v", version, model.size.toLong(),
            listOf(
                SpeechRules.CatalogFile(path, model.size.toLong(), sha(model), sources),
                SpeechRules.CatalogFile("licenses/NOTICE.txt", 5, sha("Hello".toByteArray()), emptyList(), "Hello"),
            ),
        )

    private fun store(httpsOnly: Boolean = false) = VoiceStore(folder.root, httpsOnly = httpsOnly, prepare = { _, _ -> })

    private fun staged(name: String) = File(folder.root, ".staging/v/1/$name").apply { parentFile!!.mkdirs() }

    private fun fails(block: suspend () -> Unit): String = runBlocking {
        runCatching { block() }.exceptionOrNull()!!.message.orEmpty()
    }

    @Test fun installsEveryFileOnce() = runBlocking {
        val store = store()
        assertNull(store.installed(voice()))
        store.install(voice())
        val into = store.installed(voice())!!
        assertArrayEquals(model, File(into, "onnx/model.onnx").readBytes())
        assertEquals("Hello", File(into, "licenses/NOTICE.txt").readText())
        store.install(voice())
        assertEquals(1, ranges.size)
        assertTrue(store.downloads.value.isEmpty())
    }

    @Test fun picksUpWhereADownloadStopped() = runBlocking {
        staged("onnx/model.onnx.part").writeBytes(model.copyOf(1_000_000))
        val store = store()
        store.install(voice())
        assertEquals(listOf<String?>("bytes=1000000-"), ranges)
        assertArrayEquals(model, File(store.installed(voice())!!, "onnx/model.onnx").readBytes())
    }

    @Test fun startsOverWhenTheServerIgnoresTheRange() = runBlocking {
        honourRanges = false
        staged("onnx/model.onnx.part").writeBytes(ByteArray(1_000_000))
        val store = store()
        store.install(voice())
        assertArrayEquals(model, File(store.installed(voice())!!, "onnx/model.onnx").readBytes())
    }

    @Test fun aWrongChecksumInstallsNothingAndSaysSo() = runBlocking {
        serve = model.clone().also { it[5] = 99 }
        val store = store()
        assertTrue("checksum" in fails { store.install(voice()) })
        assertNull(store.installed(voice()))
        assertTrue(store.downloads.value["v"] is Download.Failed)
        // Nothing wrong is kept to resume from.
        assertTrue(!staged("onnx/model.onnx.part").exists())
        serve = model
        store.install(voice())
        assertNotNull(store.installed(voice()))
    }

    @Test fun aLongerFileThanListedIsRefused() {
        serve = model + ByteArray(10)
        assertTrue("checksum" in fails { store().install(voice()) })
    }

    @Test fun triesTheNextSource() = runBlocking {
        val store = store()
        store.install(voice(sources = listOf("$url/missing", "$url/model")))
        assertNotNull(store.installed(voice()))
    }

    @Test fun onlyHttpsUnlessATestSaysOtherwise() {
        assertTrue("HTTPS" in fails { store(httpsOnly = true).install(voice()) })
        assertTrue(ranges.isEmpty())
    }

    @Test fun aFileOutsideTheVoiceIsRefused() {
        assertTrue("outside" in fails { store().install(voice(path = "../../escaped")) })
        assertTrue(!File(folder.root, ".staging/escaped").exists())
    }

    @Test fun aNewVersionReplacesTheOldAndRemoveTakesEverything() = runBlocking {
        val store = store()
        store.install(voice("1"))
        store.install(voice("2"))
        assertNull(store.installed(voice("1")))
        assertNotNull(store.installed(voice("2")))
        store.remove(voice("2"))
        assertNull(store.installed(voice("2")))
        assertTrue(!File(folder.root, "v").exists())
    }

    @Test fun theShippedCatalogsNameBothDownloadsOverHttps() = runBlocking {
        val voices = VoiceStore.catalog(::asset)
        assertEquals(listOf(VoiceStore.SUPERTONIC, VoiceStore.KOKORO), voices.map { it.id })
        for (voice in voices) {
            for (file in voice.files) {
                assertEquals(64, file.sha256.length)
                assertTrue(file.path, file.content != null || file.sources.all { it.startsWith("https://") } && file.sources.isNotEmpty())
                file.content?.let { assertEquals(file.path, file.sha256, sha(it.toByteArray())) }
            }
        }
        val kokoro = voices.last().files.map { it.path }
        assertTrue(kokoro.containsAll(listOf("onnx/model.onnx", "voices/af_heart.bin", "tokenizer.json", "lexicon/us_gold.json", "lexicon/us_silver.json")))
    }
}
