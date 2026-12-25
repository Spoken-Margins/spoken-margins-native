package com.spokenmargins.recording

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import com.spokenmargins.contracts.Transcriber
import com.spokenmargins.contracts.Transcript
import com.spokenmargins.contracts.TranscriptWord
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteOrder
import java.util.Locale

/** A recording's words, from the phone's own recognizer. Nothing leaves the phone. */
class OnDeviceTranscriber(private val context: Context) : Transcriber {
    /** The recognizer takes one request at a time. */
    private val one = Mutex()

    override suspend fun available(): Boolean = OnDevice.available(context)

    override suspend fun transcribe(audioPath: String): Transcript? {
        if (Build.VERSION.SDK_INT < 33 || !available()) return null
        return one.withLock {
            val pcm = File.createTempFile("words", ".pcm", context.cacheDir)
            try {
                withContext(Dispatchers.IO) { decode(audioPath, pcm) }
                if (pcm.length() == 0L) null else recognize(pcm)
            } finally {
                pcm.delete()
            }
        }
    }

    private suspend fun recognize(pcm: File): Transcript? {
        if (Build.VERSION.SDK_INT < 33) return null
        val language = Locale.getDefault().toLanguageTag()
        val text = mutableListOf<String>()
        val words = mutableListOf<TranscriptWord>()
        val done = CompletableDeferred<Unit>()
        val recognition = Recognition(context, language, onHeard = { heard ->
            if (heard.isFinal && heard.text.isNotBlank()) {
                text += heard.text.trim()
                words += heard.words
            }
        }, onEnd = { done.complete(Unit) })
        recognition.start()
        try {
            withContext(Dispatchers.IO) {
                pcm.inputStream().use { input ->
                    val buffer = ByteArray(8_192)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        recognition.write(buffer.copyOf(count))
                    }
                }
            }
            recognition.finish()
            // Far longer than recognition takes; it only ends a hung recognizer.
            val seconds = pcm.length() / (OnDevice.RATE * 2)
            withTimeoutOrNull(60_000 + seconds * 2_000) { done.await() }
        } finally {
            recognition.cancel()
        }
        val joined = text.joinToString(" ")
        return if (joined.isEmpty()) null else Transcript(joined, words, language)
    }

    /** Writes the file's audio as 16 kHz mono PCM; leaves it empty when the file can't be read. */
    private fun decode(path: String, into: File) {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(path)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: return
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val decoder = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!).also { codec = it }
            decoder.configure(format, null, null, 0)
            decoder.start()
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var resampler: Resampler? = null
            var idle = 0
            into.outputStream().buffered().use { out ->
                while (idle < 500) {
                    if (!inputDone) {
                        val index = decoder.dequeueInputBuffer(10_000)
                        if (index >= 0) {
                            val size = extractor.readSampleData(decoder.getInputBuffer(index)!!, 0)
                            if (size < 0) {
                                decoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                decoder.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }
                    val index = decoder.dequeueOutputBuffer(info, 10_000)
                    if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        rate = decoder.outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = decoder.outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    } else if (index >= 0) {
                        idle = 0
                        val buffer = decoder.getOutputBuffer(index)!!.order(ByteOrder.nativeOrder())
                        buffer.position(info.offset).limit(info.offset + info.size)
                        val shorts = buffer.asShortBuffer()
                        val samples = ShortArray(shorts.remaining()).also { shorts.get(it) }
                        val convert = resampler ?: Resampler(rate, channels).also { resampler = it }
                        out.write(convert.to16k(samples))
                        decoder.releaseOutputBuffer(index, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                    } else {
                        idle += 1
                    }
                }
            }
        } catch (_: Exception) {
            into.writeBytes(ByteArray(0))
        } finally {
            runCatching { codec?.stop() }
            codec?.release()
            extractor.release()
        }
    }
}

/** Any rate and channel count to 16 kHz mono, across buffer edges. */
class Resampler(private val rate: Int, private val channels: Int) {
    /** Where the next output sample falls, in input samples of the coming buffer. */
    private var position = 0.0

    fun to16k(interleaved: ShortArray): ByteArray {
        val count = interleaved.size / channels
        val mono = IntArray(count) { frame -> (0 until channels).sumOf { interleaved[frame * channels + it].toInt() } / channels }
        val step = rate / OnDevice.RATE.toDouble()
        val out = ByteArrayOutputStream()
        while (position < count) {
            val value = mono[position.toInt()]
            out.write(value)
            out.write(value shr 8)
            position += step
        }
        position -= count
        return out.toByteArray()
    }
}
