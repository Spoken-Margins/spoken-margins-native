package com.spokenmargins.settings

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import com.spokenmargins.contracts.NarrationEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.withContext

internal const val SAMPLE_LINE = "This is how I sound when I read to you."

/** Renders one line in [voiceId] and plays it through. Cancelling stops the sound. */
internal suspend fun playSample(narration: NarrationEngine, voiceId: String, rendered: () -> Unit = {}) = withContext(Dispatchers.Default) {
    val chunks = narration.narrate(SAMPLE_LINE, 0, voiceId).toList()
    rendered()
    val rate = chunks.firstOrNull()?.sampleRate ?: return@withContext
    val pcm = ShortArray(chunks.sumOf { it.pcm.size })
    var at = 0
    for (chunk in chunks) {
        chunk.pcm.copyInto(pcm, at)
        at += chunk.pcm.size
    }
    if (pcm.isEmpty()) return@withContext
    val track = AudioTrack.Builder()
        .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
        .setAudioFormat(
            AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
        .setTransferMode(AudioTrack.MODE_STATIC)
        .setBufferSizeInBytes(pcm.size * 2)
        .build()
    try {
        track.write(pcm, 0, pcm.size)
        track.play()
        delay(pcm.size * 1000L / rate + 100)
    } finally {
        track.release()
    }
}
