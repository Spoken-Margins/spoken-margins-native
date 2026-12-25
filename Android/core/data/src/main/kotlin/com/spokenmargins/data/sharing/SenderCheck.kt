package com.spokenmargins.data.sharing

import android.content.Context
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.TimeUnit

/** The server's answer. [status] 0 means the phone couldn't reach it. */
data class ServerAnswer(val status: Int, val body: String)

/**
 * Asks the server whether this install may make a link (`research/B4/server/internal/api/android.go`): registers the
 * install key once with a Play Integrity token, then signs the request with it.
 */
class SenderCheck(
    context: Context,
    private val proof: LinkProof,
    private val server: String = "https://spokenmargins.proximitytoprogress.com",
    private val now: () -> Long = { System.currentTimeMillis() / 1000 },
) {
    private val saved = context.getSharedPreferences("link-sender", Context.MODE_PRIVATE)
    private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .callTimeout(30, TimeUnit.SECONDS).build()
    // The server wants each request's counter above the last, so one at a time.
    private val one = Mutex()

    suspend fun ask(): ServerAnswer = one.withLock {
        withContext(Dispatchers.IO) {
            try {
                var answer = if (saved.getBoolean(REGISTERED, false)) signed() else register() ?: signed()
                // The server forgets a key after 90 days without use: register it again, once.
                if (answer.status == 401 && "unknown_key" in answer.body) answer = register() ?: signed()
                answer
            } catch (error: CancellationException) {
                throw error
            } catch (error: IOException) {
                ServerAnswer(0, "")
            } catch (error: Exception) {
                // Play services missing or refusing, or the Keystore failing.
                ServerAnswer(401, "")
            }
        }
    }

    /** Null when the key is registered; otherwise the answer that says why not. */
    private suspend fun register(): ServerAnswer? {
        saved.edit().putBoolean(REGISTERED, false).apply()
        val asked = post("/api/v1/attest/challenge", ByteArray(0))
        if (asked.status != 200) return asked
        val challenge = Json.parseToJsonElement(asked.body).jsonObject.getValue("challenge").jsonPrimitive.content
        val publicKey = base64(proof.publicKey())
        val token = proof.integrityToken(requestHash(publicKey, challenge))
        val body = buildJsonObject {
            put("publicKey", publicKey)
            put("challenge", challenge)
            put("integrityToken", token)
        }.toString()
        val answer = post("/api/v1/attest/android/register", body.toByteArray())
        if (answer.status != 201 && answer.status != 409) return answer
        saved.edit().putBoolean(REGISTERED, true).apply()
        return null
    }

    private fun signed(): ServerAnswer {
        val path = "/api/v1/links/sender"
        val counter = saved.getInt(COUNTER, 0) + 1
        check(saved.edit().putInt(COUNTER, counter).commit())
        val time = now()
        val count = ByteBuffer.allocate(4).putInt(counter).array()
        val body = buildJsonObject { put("phone", proof.phoneMark()) }.toString().toByteArray()
        val assertion = count + proof.sign(clientData("POST", path, time, body) + count)
        return post(
            path, body,
            mapOf(
                "X-SM-Key-Id" to base64(sha256(proof.publicKey())),
                "X-SM-Assertion" to base64(assertion),
                "X-SM-Time" to time.toString(),
            ),
        )
    }

    private fun post(path: String, body: ByteArray, headers: Map<String, String> = emptyMap()): ServerAnswer {
        val request = Request.Builder().url(server + path).post(body.toRequestBody("application/json".toMediaType()))
        headers.forEach { (name, value) -> request.header(name, value) }
        return client.newCall(request.build()).execute().use { ServerAnswer(it.code, it.peekBody(64 * 1024L).string()) }
    }

    companion object {
        private const val REGISTERED = "registered"
        private const val COUNTER = "counter"

        private fun base64(bytes: ByteArray) = Base64.getEncoder().encodeToString(bytes)
        private fun sha256(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)

        /** The server's `AndroidRequestHash`. */
        fun requestHash(publicKey: String, challenge: String): String = Base64.getUrlEncoder().withoutPadding()
            .encodeToString(sha256("spokenmargins-android-register-v1\n$publicKey\n$challenge".toByteArray()))

        /** The server's `ClientData`. */
        fun clientData(method: String, path: String, time: Long, body: ByteArray): ByteArray {
            val hash = sha256(body).joinToString("") { "%02x".format(it) }
            return "spokenmargins-assertion-v1\n$method\n$path\n$time\n$hash".toByteArray()
        }
    }
}
