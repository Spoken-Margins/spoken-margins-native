package com.spokenmargins.core.voices

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream

/**
 * Nothing identifying leaves the phone. From 1.29.0, ONNX Runtime's Android build starts an uploader to Microsoft when
 * the app launches and keeps a device id. This looks inside the library the app ships, so an upgrade that brings it
 * back fails here.
 */
class OnnxPrivacyTest {
    private val aar = ZipFile(System.getProperty("sm.onnxAar")!!)

    private fun bytes(name: String) = aar.getInputStream(aar.getEntry(name)!!).use { it.readBytes() }

    @Test fun nothingStartsWithTheApp() {
        val manifest = bytes("AndroidManifest.xml").decodeToString()
        for (tag in listOf("<provider", "<service", "<receiver", "uses-permission")) assertFalse(tag, tag in manifest)
    }

    @Test fun noReportingClasses() {
        val names = mutableListOf<String>()
        ZipInputStream(bytes("classes.jar").inputStream()).use { jar ->
            while (true) names += jar.nextEntry?.name ?: break
        }
        assertTrue("classes.jar was read", "ai/onnxruntime/OrtSession.class" in names)
        assertEquals(emptyList<String>(), names.filter { "telemetry" in it.lowercase() })
    }

    @Test fun theNativeLibraryHasNowhereToSendTo() {
        val libraries = aar.entries().asSequence().map { it.name }.filter { it.startsWith("jni/") && it.endsWith(".so") }.toList()
        assertTrue(libraries.isNotEmpty())
        for (name in libraries) {
            val contents = bytes(name).toString(Charsets.ISO_8859_1)
            assertFalse(name, "events.data.microsoft.com" in contents)
        }
    }
}
