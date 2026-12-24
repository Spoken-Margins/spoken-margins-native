package com.spokenmargins.player

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Writes mono 16-bit PCM as a WAV file, which the player joins to the next with no gap. */
fun writeWav(file: File, sampleRate: Int, pcm: ShortArray) {
    val data = ByteBuffer.allocate(44 + pcm.size * 2).order(ByteOrder.LITTLE_ENDIAN)
    data.put("RIFF".toByteArray()).putInt(36 + pcm.size * 2).put("WAVEfmt ".toByteArray())
    data.putInt(16).putShort(1).putShort(1).putInt(sampleRate).putInt(sampleRate * 2).putShort(2).putShort(16)
    data.put("data".toByteArray()).putInt(pcm.size * 2)
    data.asShortBuffer().put(pcm)
    file.parentFile?.mkdirs()
    file.writeBytes(data.array())
}
