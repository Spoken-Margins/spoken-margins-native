package com.spokenmargins.bridge

import com.spokenmargins.contracts.LibraryItem
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Runs the real Swift core, built for this computer, through the same JNI entry point the phone uses. */
class SwiftCoreTest {
    @get:Rule val folder = TemporaryFolder()

    @Before fun hasHostBuild() = assumeTrue("run scripts/build-core.sh host", File(System.getProperty("smcore.path")!!).exists())

    private fun input(vararg fields: Pair<String, String>) = JsonObject(fields.associate { it.first to JsonPrimitive(it.second) })

    @Test fun textAddedThroughTheBridgeIsInTheLibrary() = runTest {
        SwiftCore.open(folder.newFolder("files"), folder.newFolder("cache"))
        SwiftCore.call<JsonObject, JsonObject>("library.addText", input("title" to "Tides — №1 🌊", "text" to "The sea."))
        val items = SwiftCore.call<List<LibraryItem>>("library.list")
        assertEquals(listOf("Tides — №1 🌊"), items.map { it.title })
        assertEquals(8, items.single().textCharacterCount)
    }

    @Test fun aRealPacketReads() = runTest {
        val packet = File(System.getProperty("repository.root")!!, "Contracts/fixtures/web-packets/web-voice.spokenmargins")
        val read = SwiftCore.call<JsonObject, JsonObject>("packets.read", input("path" to packet.path, "extractTo" to folder.newFolder().path))
        assertTrue(read.getValue("layers").jsonArray.isNotEmpty())
    }

    @Test fun aSwiftErrorIsAnException() {
        val error = assertThrows(SwiftCoreException::class.java) { runTest { SwiftCore.call<JsonObject>("nope") } }
        assertEquals("unknown_method", error.code)
    }
}
