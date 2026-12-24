package com.spokenmargins.data.library

import kotlinx.coroutines.runBlocking
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.OkHttpClient
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException

class EpisodeFetchTest {
    @get:Rule val folder = TemporaryFolder()
    private val server = MockWebServer()
    private val audio = ByteArray(300_000) { (it % 251).toByte() }

    @Before fun start() = server.start()
    @After fun stop() = server.close()

    private fun fetch() = EpisodeFetch(OkHttpClient.Builder().retryOnConnectionFailure(false).build(), folder.root)
    private fun url() = server.url("/salt.m4a?token=1").toString()
    private fun body(bytes: ByteArray) = Buffer().write(bytes)

    @Test fun aStoppedDownloadCarriesOnFromWhereItWas() = runBlocking {
        val half = audio.copyOfRange(0, 120_000)
        // Promises the whole file and sends less, as a dropped connection does.
        server.enqueue(MockResponse.Builder().addHeader("ETag", "\"v1\"").body(body(half))
            .setHeader("Content-Length", audio.size.toString()).build())
        assertThrows(IOException::class.java) { runBlocking { fetch().fetch("e", url()) { _, _ -> } } }
        server.takeRequest()
        server.enqueue(MockResponse.Builder().code(206).body(body(audio.copyOfRange(120_000, audio.size))).build())
        val result = fetch().fetch("e", url()) { _, _ -> }
        val request = server.takeRequest()
        assertEquals("bytes=120000-", request.headers["Range"])
        assertEquals("\"v1\"", request.headers["If-Range"])
        assertTrue(result.ok)
        assertEquals("m4a", result.file.extension)
        assertArrayEquals(audio, result.file.readBytes())
    }

    @Test fun aChangedFileStartsOverRatherThanSplicingTwo() = runBlocking {
        server.enqueue(MockResponse.Builder().addHeader("ETag", "\"v1\"").body(body(audio.copyOfRange(0, 1_000)))
            .setHeader("Content-Length", audio.size.toString()).build())
        assertThrows(IOException::class.java) { runBlocking { fetch().fetch("e", url()) { _, _ -> } } }
        server.enqueue(MockResponse.Builder().code(200).body(body(audio.reversedArray())).build())
        assertArrayEquals(audio.reversedArray(), fetch().fetch("e", url()) { _, _ -> }.file.readBytes())
    }

    @Test fun aRefusalIsNotRetriedAndABusyServerIs() = runBlocking {
        server.enqueue(MockResponse.Builder().code(403).body("no").build())
        assertFalse(fetch().fetch("e", url()) { _, _ -> }.ok)
        server.enqueue(MockResponse.Builder().code(503).build())
        assertThrows(IOException::class.java) { runBlocking { fetch().fetch("e", url()) { _, _ -> } } }
        Unit
    }
}
