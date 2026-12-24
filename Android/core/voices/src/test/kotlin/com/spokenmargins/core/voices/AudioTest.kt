package com.spokenmargins.core.voices

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Random
import kotlin.math.abs
import kotlin.math.sin

class AudioTest {
    private fun signal(rate: Int, vararg parts: Pair<Double, Float>): FloatArray = Audio.join(
        parts.map { (seconds, level) -> FloatArray((rate * seconds).toInt()) { level * sin(it * 0.07).toFloat() } }
    )

    @Test fun trimKeepsWhatSessionKitKeeps() = runBlocking {
        val random = Random(1)
        val cases = listOf(
            signal(24_000, 0.6 to 0f, 1.0 to 0.3f, 0.8 to 0f),
            signal(44_100, 0.02 to 0f, 0.5 to 0.3f),
            signal(24_000, 0.5 to 0.3f, 0.01 to 0f),
            signal(24_000, 0.4 to 0.009f, 0.3 to 0.02f, 0.4 to 0.009f),
            FloatArray(30_000) { (random.nextGaussian() * if (it in 9_000..20_000) 0.1 else 0.002).toFloat() },
            signal(24_000, 1.0 to 0f),
        )
        for ((index, samples) in cases.withIndex()) {
            val rate = if (index == 1) 44_100 else 24_000
            val mine = Audio.speechRange(samples, rate) ?: samples.indices
            assertEquals("case $index", swiftSpeechRange(samples, rate), mine)
        }
        assertNull(Audio.speechRange(FloatArray(10), 24_000))
    }

    @Test fun levellingNeverClipsAndAddsThePause() {
        val pcm = Audio.level(floatArrayOf(0.8f, -0.8f, 0.1f), 1_000, gain = 2f, pauseMs = 120)
        assertEquals(123, pcm.size)
        assertEquals(0.891f * 32767, pcm[0].toFloat(), 2f)
        assertEquals(pcm[0].toInt(), -pcm[1])
        // The quiet sample keeps its place beside the loud one.
        assertEquals(pcm[0] / 8f, pcm[2].toFloat(), 2f)
        assertTrue(pcm.drop(3).all { it.toInt() == 0 })
    }

    private fun wav(channels: Int, rate: Int, dataSize: Int, samples: ShortArray): ByteArray {
        val bytes = ByteBuffer.allocate(44 + samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        bytes.put("RIFF".toByteArray()).putInt(36 + samples.size * 2).put("WAVEfmt ".toByteArray()).putInt(16)
        bytes.putShort(1).putShort(channels.toShort()).putInt(rate).putInt(rate * channels * 2)
        bytes.putShort((channels * 2).toShort()).putShort(16).put("data".toByteArray()).putInt(dataSize)
        samples.forEach { bytes.putShort(it) }
        return bytes.array()
    }

    @Test fun readsThePhoneVoicesFiles() {
        val stereo = Wav.read(wav(2, 22_050, 8, shortArrayOf(16_384, 0, -16_384, -16_384)))
        assertEquals(22_050, stereo.sampleRate)
        assertEquals(listOf(0.25f, -0.5f), stereo.samples.toList())
        // An engine that streamed the file and left the size at zero.
        assertEquals(2, Wav.read(wav(1, 16_000, 0, shortArrayOf(1, 2))).samples.size)
    }

    @Test(expected = java.io.IOException::class) fun refusesAFileThatIsNotSound() {
        Wav.read("not a sound file".toByteArray())
    }

    @Test(expected = IllegalStateException::class) fun refusesASilentModel() = Audio.check(FloatArray(100) { abs(0f) })
}
