package com.spokenmargins.recording

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class HeardWordsTest {
    private fun guess(text: String) = Heard(text, emptyList(), isFinal = false)

    @Test fun aPauseBetweenResultsIsAPauseBetweenWords() {
        val heard = HeardWords()
        heard.take(guess("salt was money"), 2_000)
        val words = heard.take(guess("salt was money stop margin"), 9_000)
        assertEquals(listOf("salt", "was", "money", "stop", "margin"), words.map { it.text })
        assertTrue(words[3].startMs - words[2].endMs > 5_000)
        assertTrue(words[4].startMs - words[3].endMs < 100)
    }

    @Test fun punctuationArrivingLaterKeepsTheTimes() {
        val heard = HeardWords()
        val first = heard.take(guess("salt stop"), 2_000)
        val second = heard.take(guess("Salt, stop margin"), 3_000)
        assertEquals(first.map { it.startMs }, second.take(2).map { it.startMs })
    }

    @Test fun aFinishedSegmentStaysAndTheNextFollowsIt() {
        val heard = HeardWords()
        val done = heard.take(Heard("salt", emptyList(), isFinal = true), 1_000)
        val next = heard.take(guess("margin"), 1_000)
        assertTrue(next.single().startMs >= done.single().endMs)
    }

    @Test fun threeSamplesBecomeOneAndAnyRateBecomes16k() {
        assertEquals(2, OnDevice.downsample(shortArrayOf(3, 6, 9), 3).size)
        assertEquals(6, OnDevice.downsample(shortArrayOf(3, 6, 9), 3)[0].toInt())
        // One second of 44.1 kHz stereo, in two uneven buffers, is one second at 16 kHz.
        val resampler = Resampler(44_100, 2)
        val bytes = resampler.to16k(ShortArray(20_001 * 2)).size + resampler.to16k(ShortArray(24_099 * 2)).size
        assertEquals(32_000.0, bytes.toDouble(), 4.0)
    }
}
