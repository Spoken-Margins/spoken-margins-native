package com.spokenmargins.player

import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

class NarrationTimelineTest {
    @Test fun placesAndTimesAgreeInsideRenderedChunks() {
        val timeline = NarrationTimeline(length = 300, startChar = 100)
        timeline.add(100, 150, 4_000)
        timeline.add(150, 200, 6_000)
        val start = 100 * NarrationTimeline.MS_PER_CHAR
        assertEquals(start, timeline.msOfChar(100))
        assertEquals(start + 2_000, timeline.msOfChar(125))
        assertEquals(start + 7_000, timeline.msOfChar(175))
        assertEquals(1 to 3_000L, timeline.locate(start + 7_000))
        assertNull("not rendered yet", timeline.locate(start + 10_000))
        assertFalse(timeline.rendered(99))
        assertTrue(timeline.rendered(199))
        assertFalse(timeline.rendered(200))
    }

    @Test fun theLengthIsAnEstimateUntilEverythingIsRendered() {
        val timeline = NarrationTimeline(length = 200, startChar = 0)
        assertEquals(200 * NarrationTimeline.MS_PER_CHAR, timeline.durationMs)
        timeline.add(0, 200, 9_000)
        timeline.complete = true
        assertEquals(9_000, timeline.durationMs)
        assertEquals(200, timeline.charOfMs(60_000))
        assertEquals(0, NarrationTimeline(10, 0).charOfMs(0))
    }

    @Test fun wavHeaderDescribesMonoSixteenBitAudio() {
        val file = File.createTempFile("chunk", ".wav").apply { deleteOnExit() }
        writeWav(file, 24_000, shortArrayOf(1, -2, 3))
        val data = ByteBuffer.wrap(file.readBytes()).order(ByteOrder.LITTLE_ENDIAN)
        assertEquals(50, file.length())
        assertEquals(1, data.getShort(22).toInt())
        assertEquals(24_000, data.getInt(24))
        assertEquals(6, data.getInt(40))
        assertEquals(-2, data.getShort(46).toInt())
    }

    @Test fun placesSurviveARelaunchAndABrokenFileStartsEmpty() {
        val file = File.createTempFile("player", ".json").apply { deleteOnExit() }
        file.writeText("{not json")
        val store = FilePlaceStore(file)
        assertNull(store.lastItemId)
        store.lastItemId = "a"
        store.queue = listOf("b", "c")
        store.savePlace("a", SavedPlace(5_000, durationMs = 9_000))
        val again = FilePlaceStore(file)
        assertEquals("a", again.lastItemId)
        assertEquals(listOf("b", "c"), again.queue)
        assertEquals(5_000L, again.place("a")?.positionMs)
    }
}
