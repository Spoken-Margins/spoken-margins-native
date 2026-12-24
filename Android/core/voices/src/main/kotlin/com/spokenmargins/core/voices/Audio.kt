package com.spokenmargins.core.voices

import kotlin.math.abs
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Mono audio in -1..1, as the models make it. */
class Speech(val samples: FloatArray, val sampleRate: Int)

internal object Audio {
    // The numbers and the reasons for them are SessionKit's SpeechSilenceTrim; SpeechTrimTest holds this to it.
    private const val WINDOW_SECONDS = 0.010
    private const val SILENCE_FLOOR = 0.01
    private const val LEADING_PAD_SECONDS = 0.05
    private const val TRAILING_PAD_SECONDS = 0.12

    /** The models leave half a second or more of silence around every piece, which sounds like a stall at each seam. */
    fun trimSilence(samples: FloatArray, sampleRate: Int): FloatArray {
        val range = speechRange(samples, sampleRate) ?: return samples
        return samples.copyOfRange(range.first, range.last + 1)
    }

    fun speechRange(samples: FloatArray, sampleRate: Int): IntRange? {
        val window = (sampleRate * WINDOW_SECONDS).roundToInt()
        if (window <= 0 || samples.size < window) return null
        val floor = SILENCE_FLOOR.toFloat().toDouble() * SILENCE_FLOOR.toFloat() * window
        fun hasSpeech(index: Int): Boolean {
            var energy = 0.0
            for (at in index * window until (index + 1) * window) energy += samples[at].toDouble() * samples[at]
            return energy > floor
        }
        val count = samples.size / window
        val first = (0 until count).firstOrNull(::hasSpeech) ?: return null
        val last = (count - 1 downTo 0).first(::hasSpeech)
        val start = maxOf(0, first * window - (sampleRate * LEADING_PAD_SECONDS).roundToInt())
        val end = min(samples.size, (last + 1) * window + (sampleRate * TRAILING_PAD_SECONDS).roundToInt())
        return start until end
    }

    /** Refuses a model's garbage before it reaches a listener's ears. */
    fun check(samples: FloatArray) {
        check(samples.isNotEmpty()) { "The voice made no audio." }
        var peak = 0f
        for (sample in samples) {
            check(sample.isFinite()) { "The voice made invalid audio." }
            peak = maxOf(peak, abs(sample))
        }
        check(peak > 0.000_001f) { "The voice made only silence." }
    }

    /** -1 dBFS: the loudest any sample may be after [level]. */
    private const val PEAK = 0.891f

    /**
     * 16-bit PCM at [gain], followed by [pauseMs] of silence. A piece whose peak would clip takes less gain, so a
     * voice is raised as far as it can be without distortion.
     */
    fun level(samples: FloatArray, sampleRate: Int, gain: Float, pauseMs: Int): ShortArray {
        var peak = 0f
        for (sample in samples) peak = maxOf(peak, abs(sample))
        val applied = if (peak * gain > PEAK) PEAK / peak else gain
        val pause = (sampleRate.toLong() * pauseMs / 1000).toInt()
        val out = ShortArray(samples.size + pause)
        for (i in samples.indices) out[i] = (samples[i] * applied).coerceIn(-1f, 1f).times(32767f).toInt().toShort()
        return out
    }

    /** Root mean square, for tests and for telling speech from silence. */
    fun rms(samples: FloatArray): Double = sqrt(samples.sumOf { it.toDouble() * it } / maxOf(1, samples.size))

    fun join(parts: List<FloatArray>): FloatArray {
        val out = FloatArray(parts.sumOf { it.size })
        var at = 0
        for (part in parts) {
            part.copyInto(out, at)
            at += part.size
        }
        return out
    }
}
