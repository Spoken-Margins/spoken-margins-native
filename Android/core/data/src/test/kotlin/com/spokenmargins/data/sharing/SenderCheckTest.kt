package com.spokenmargins.data.sharing

import android.content.Context
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.util.Base64

/** The order of the calls and what each carries. The server's side of it is tested in research/B4/server. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class SenderCheckTest {
    private val context: Context = RuntimeEnvironment.getApplication()
    private val asked = mutableListOf<String>()
    private val counters = mutableListOf<Int>()
    private var forgotten = false
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/") { exchange ->
            val path = exchange.requestURI.path
            asked += path.substringAfterLast('/')
            exchange.requestHeaders.getFirst("X-SM-Assertion")?.let {
                counters += ByteBuffer.wrap(Base64.getDecoder().decode(it)).int
            }
            val (status, body) = when {
                path.endsWith("challenge") -> 200 to """{"challenge":"c1"}"""
                path.endsWith("register") -> 201 to "{}"
                forgotten -> (401 to """{"error":"unknown_key"}""").also { forgotten = false }
                else -> 200 to """{"permit":"p"}"""
            }
            exchange.sendResponseHeaders(status, body.length.toLong())
            exchange.responseBody.use { it.write(body.toByteArray()) }
        }
        start()
    }
    private val proof = object : LinkProof {
        override fun publicKey() = ByteArray(65)
        override fun sign(data: ByteArray) = ByteArray(8)
        override suspend fun integrityToken(requestHash: String) = "token"
        override fun phoneMark() = "ab".repeat(32)
    }
    private fun check() = SenderCheck(context, proof, server = "http://127.0.0.1:${server.address.port}")

    @After fun stop() = server.stop(0)

    @Test fun registersOnceAndCountsUp() = runBlocking {
        assertEquals(200, check().ask().status)
        // A new run of the app: still registered, and the counter keeps climbing, or the server calls it a replay.
        assertEquals(200, check().ask().status)
        assertEquals(listOf("challenge", "register", "sender", "sender"), asked)
        assertEquals(listOf(1, 2), counters)
    }

    @Test fun registersAgainWhenTheServerHasForgottenTheKey() = runBlocking {
        check().ask()
        forgotten = true
        asked.clear()
        assertEquals(200, check().ask().status)
        assertEquals(listOf("sender", "challenge", "register", "sender"), asked)
    }

    @Test fun noServerIsSaidAsNoConnection() = runBlocking {
        server.stop(0)
        assertEquals(0, check().ask().status)
    }
}
