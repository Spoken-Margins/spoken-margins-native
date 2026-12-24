package com.spokenmargins.data.sharing

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** Which file gets sent. The codec itself only runs on a phone. */
class VoiceShrinkTest {
    @get:Rule val folder = TemporaryFolder()

    private fun recording() = folder.newFile().apply { writeBytes(ByteArray(1_000)) }

    private fun shrink(size: Int, seconds: (String) -> Long? = { 9_000L }, ok: Boolean = true): File? = runBlocking {
        val source = recording()
        shrunkCopy(source, File(folder.root, "out/small.m4a"), { _, to -> to.writeBytes(ByteArray(size)); ok }, seconds)
    }

    @Test fun aSmallerCopyOfTheSameLengthIsSent() = assertEquals(400L, shrink(400)!!.length())

    @Test fun aCopyThatIsNoSmallerOrEmptyIsNot() {
        assertNull(shrink(1_000))
        assertNull(shrink(0))
    }

    @Test fun aCopyThatLostAudioOrCannotBeReadIsNot() {
        assertNull(shrink(400, { if (it.endsWith("small.m4a")) 4_000L else 9_000L }))
        assertNull(shrink(400, { if (it.endsWith("small.m4a")) null else 9_000L }))
    }

    @Test fun aFailedEncodeSendsTheRecording() {
        assertNull(shrink(400, ok = false))
        assertNull(runBlocking { shrunkCopy(recording(), File(folder.root, "x.m4a"), { _, _ -> error("no codec") }, { 1L }) })
    }
}
