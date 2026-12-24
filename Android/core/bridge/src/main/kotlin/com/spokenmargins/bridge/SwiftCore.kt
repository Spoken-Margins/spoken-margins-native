package com.spokenmargins.bridge

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.serializer
import java.io.File
import java.security.KeyStore
import java.security.cert.X509Certificate
import java.util.Base64

/** A failure the Swift core reported. [code] is stable; the message is readable. */
class SwiftCoreException(val code: String, message: String) : Exception(message)

/** Calls the iPhone app's domain code. Every method is listed in Android/bridge/Sources/AndroidCore/Handlers. */
object SwiftCore {
    val json = Json { ignoreUnknownKeys = true; explicitNulls = false; encodeDefaults = true }

    suspend inline fun <reified I, reified O> call(method: String, input: I): O =
        call(method, input, serializer<I>(), serializer<O>())

    suspend inline fun <reified O> call(method: String): O = call(method, JsonObject(emptyMap()))

    suspend fun <I, O> call(method: String, input: I, inputType: KSerializer<I>, outputType: KSerializer<O>): O =
        withContext(Dispatchers.IO) {
            val reply = NativeCore.call(method, json.encodeToString(inputType, input).encodeToByteArray()).decodeToString()
            val fields: Map<String, JsonElement> = json.parseToJsonElement(reply).jsonObject
            fields["error"]?.jsonObject?.let { error ->
                throw SwiftCoreException(error.getValue("code").jsonPrimitive.content, error.getValue("message").jsonPrimitive.content)
            }
            json.decodeFromJsonElement(outputType, fields.getValue("ok"))
        }

    @Serializable
    private data class Open(val filesDir: String, val cacheDir: String, val caBundle: String?)

    private val opening = Mutex()
    private var openedFiles: File? = null

    /** Opens the Library. Anything that can start the process (a screen, a service, a worker) calls it first; later calls return at once. */
    suspend fun open(filesDir: File, cacheDir: File) = opening.withLock {
        if (openedFiles == filesDir) return@withLock
        val bundle = withContext(Dispatchers.IO) { writeRootCertificates(File(cacheDir, "roots.pem").apply { parentFile?.mkdirs() }) }
        call<Open, JsonObject>("core.open", Open(filesDir.path, cacheDir.path, bundle?.path))
        openedFiles = filesDir
    }

    private fun writeRootCertificates(into: File): File? {
        val store = runCatching { KeyStore.getInstance("AndroidCAStore").apply { load(null) } }.getOrNull() ?: return null
        val encoder = Base64.getMimeEncoder(64, "\n".toByteArray())
        into.bufferedWriter().use { out ->
            for (alias in store.aliases()) {
                // User-added roots start with "user:". Apps don't trust those by default, so neither does the core.
                val certificate = store.getCertificate(alias).takeIf { alias.startsWith("system:") } as? X509Certificate ?: continue
                out.write("-----BEGIN CERTIFICATE-----\n${encoder.encodeToString(certificate.encoded)}\n-----END CERTIFICATE-----\n")
            }
        }
        return into
    }
}
