package com.spokenmargins.margins

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import com.spokenmargins.contracts.Chapter
import com.spokenmargins.contracts.NarrationEngine
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.withContext
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.coroutines.coroutineContext
import kotlin.math.PI
import kotlin.math.min
import kotlin.math.sin

const val EPISODE_RATE = 24_000
private const val LEAD_IN_SOURCE_MS = 8_000L

/** Mono 16-bit sound. */
class Pcm(val rate: Int, val samples: ShortArray)

/** Reads a stretch of an audio file; null when it can't be read. */
fun interface AudioDecoder {
    suspend fun decode(path: String, fromMs: Long, toMs: Long): Pcm?
}

data class RenderedEpisode(val path: String, val chapters: List<Chapter>, val marginIds: List<String>, val durationMs: Long)

/** Makes the week's episode as one WAV file with a chapter for each Margin. A piece that can't be made is left out. */
class ListenBackRenderer(
    private val narration: NarrationEngine,
    private val decoder: AudioDecoder,
    /** The downloaded file of a recording, or null. */
    private val localAudio: suspend (String) -> String?,
    private val dispatcher: CoroutineDispatcher = Dispatchers.Default,
) {
    suspend fun render(script: List<ScriptPart>, output: File): RenderedEpisode = withContext(dispatcher) {
        output.parentFile?.mkdirs()
        val unfinished = File(output.path + ".part")
        val chapters = mutableListOf<Chapter>()
        val ids = mutableListOf<String>()
        var written = 0L
        try {
            RandomAccessFile(unfinished, "rw").use { file ->
                file.setLength(0)
                file.write(ByteArray(HEADER))
                for (part in script) {
                    coroutineContext.ensureActive()
                    val id = part.marginId
                    if (id != null && ids.lastOrNull() != id) {
                        ids += id
                        chapters += Chapter("lb-$id", part.chapterTitle, startMs = written * 1000 / EPISODE_RATE)
                    }
                    for (samples in sound(part.segment)) {
                        val bytes = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
                        bytes.asShortBuffer().put(samples)
                        file.write(bytes.array())
                        written += samples.size
                    }
                }
                file.seek(0)
                file.write(wavHeader(written * 2))
            }
            check(unfinished.renameTo(output)) { "The episode couldn't be saved." }
        } finally {
            unfinished.delete()
        }
        RenderedEpisode(output.path, chapters, ids, written * 1000 / EPISODE_RATE)
    }

    private suspend fun sound(segment: Segment): List<ShortArray> = when (segment) {
        is Segment.Line -> speak(segment.text)
        Segment.Tone -> listOf(tone())
        is Segment.Gap -> listOf(ShortArray((segment.ms * EPISODE_RATE / 1000).toInt()))
        is Segment.Audio -> read(segment.path, 0, Long.MAX_VALUE) ?: segment.fallback?.let { speak(it) }.orEmpty()
        is Segment.LeadIn -> localAudio(segment.itemId)
            ?.let { read(it, (segment.atMs - LEAD_IN_SOURCE_MS).coerceAtLeast(0), segment.atMs) }
            ?: segment.fallback?.let { speak(it) }.orEmpty()
    }

    private suspend fun read(path: String, fromMs: Long, toMs: Long): List<ShortArray>? = try {
        decoder.decode(path, fromMs, toMs)?.takeIf { it.samples.isNotEmpty() }?.let { listOf(resample(it)) }
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        null
    }

    private suspend fun speak(text: String): List<ShortArray> = try {
        val spoken = mutableListOf<ShortArray>()
        narration.narrate(text).collect { spoken += resample(Pcm(it.sampleRate, it.pcm)) }
        spoken
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        emptyList()
    }

    private fun tone(): ShortArray {
        val count = EPISODE_RATE * 3 / 10
        val fade = EPISODE_RATE / 50
        return ShortArray(count) { i ->
            val gain = min(1.0, min(i, count - 1 - i).toDouble() / fade) * 0.2
            (sin(2 * PI * 660 * i / EPISODE_RATE) * gain * Short.MAX_VALUE).toInt().toShort()
        }
    }

    private companion object {
        const val HEADER = 44

        fun wavHeader(dataBytes: Long): ByteArray = ByteBuffer.allocate(HEADER).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray()).putInt((dataBytes + HEADER - 8).toInt()).put("WAVEfmt ".toByteArray())
            putInt(16).putShort(1).putShort(1).putInt(EPISODE_RATE).putInt(EPISODE_RATE * 2).putShort(2).putShort(16)
            put("data".toByteArray()).putInt(dataBytes.toInt())
        }.array()
    }
}

/** Linear resampling to the episode's rate. */
fun resample(pcm: Pcm, rate: Int = EPISODE_RATE): ShortArray {
    if (pcm.rate == rate || pcm.samples.isEmpty()) return pcm.samples
    val count = (pcm.samples.size.toLong() * rate / pcm.rate).toInt()
    return ShortArray(count) { i ->
        val at = i.toDouble() * pcm.rate / rate
        val low = at.toInt().coerceAtMost(pcm.samples.size - 1)
        val high = (low + 1).coerceAtMost(pcm.samples.size - 1)
        (pcm.samples[low] + (pcm.samples[high] - pcm.samples[low]) * (at - low)).toInt().toShort()
    }
}

/** Android's own decoders: whatever a podcast or a Margin is recorded in. */
class MediaCodecDecoder : AudioDecoder {
    override suspend fun decode(path: String, fromMs: Long, toMs: Long): Pcm? = withContext(Dispatchers.IO) {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(path)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: return@withContext null
            val format = extractor.getTrackFormat(track)
            extractor.selectTrack(track)
            val fromUs = fromMs * 1000
            val toUs = if (toMs >= Long.MAX_VALUE / 1000) Long.MAX_VALUE else toMs * 1000
            extractor.seekTo(fromUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val decoder = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!).also { codec = it }
            decoder.configure(format, null, null, 0)
            decoder.start()
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var floats = false
            val chunks = mutableListOf<ShortArray>()
            val info = MediaCodec.BufferInfo()
            var fed = false
            var quiet = 0
            while (quiet < 500) {
                coroutineContext.ensureActive()
                if (!fed) {
                    val input = decoder.dequeueInputBuffer(10_000)
                    if (input >= 0) {
                        val size = extractor.readSampleData(decoder.getInputBuffer(input)!!, 0)
                        val time = extractor.sampleTime
                        if (size < 0 || time > toUs) {
                            decoder.queueInputBuffer(input, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            fed = true
                        } else {
                            decoder.queueInputBuffer(input, 0, size, time, 0)
                            extractor.advance()
                        }
                    }
                }
                val output = decoder.dequeueOutputBuffer(info, 10_000)
                if (output == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val made = decoder.outputFormat
                    rate = made.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = made.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    floats = made.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                        made.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                }
                if (output < 0) {
                    quiet++
                    continue
                }
                quiet = 0
                val buffer = decoder.getOutputBuffer(output)!!.order(ByteOrder.nativeOrder())
                buffer.position(info.offset).limit(info.offset + info.size)
                val mono = mono(buffer, channels, floats)
                decoder.releaseOutputBuffer(output, false)
                // Only the part between the two times; the seek lands on a sync frame before [fromMs].
                val skip = ((fromUs - info.presentationTimeUs) * rate / 1_000_000).coerceIn(0, mono.size.toLong()).toInt()
                val keep = if (toUs == Long.MAX_VALUE) mono.size
                else ((toUs - info.presentationTimeUs) * rate / 1_000_000).coerceIn(0, mono.size.toLong()).toInt()
                if (keep > skip) chunks += mono.copyOfRange(skip, keep)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
            }
            val all = ShortArray(chunks.sumOf { it.size })
            var at = 0
            for (chunk in chunks) {
                chunk.copyInto(all, at)
                at += chunk.size
            }
            Pcm(rate, all)
        } finally {
            runCatching { codec?.release() }
            extractor.release()
        }
    }

    private fun mono(buffer: ByteBuffer, channels: Int, floats: Boolean): ShortArray {
        val count = channels.coerceAtLeast(1)
        return if (floats) {
            val samples = buffer.asFloatBuffer()
            ShortArray(samples.remaining() / count) { i ->
                var sum = 0f
                for (c in 0 until count) sum += samples.get(i * count + c)
                (sum / count).coerceIn(-1f, 1f).times(Short.MAX_VALUE).toInt().toShort()
            }
        } else {
            val samples = buffer.asShortBuffer()
            ShortArray(samples.remaining() / count) { i ->
                var sum = 0
                for (c in 0 until count) sum += samples.get(i * count + c)
                (sum / count).toShort()
            }
        }
    }
}
