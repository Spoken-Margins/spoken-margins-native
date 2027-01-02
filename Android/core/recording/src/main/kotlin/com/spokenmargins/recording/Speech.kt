package com.spokenmargins.recording

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.annotation.RequiresApi
import com.spokenmargins.contracts.TranscriptWord
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean

/** What one recognizer result said. [words] is empty when the recognizer gave no timings. */
data class Heard(val text: String, val words: List<TranscriptWord>, val isFinal: Boolean)

/** The phone's own recognizer fed with audio the app already has, so nothing is sent off the phone and no second
 * microphone is opened. Android 13 and later. */
object OnDevice {
    const val RATE = 16_000

    fun available(context: Context): Boolean =
        Build.VERSION.SDK_INT >= 33 && SpeechRecognizer.isOnDeviceRecognitionAvailable(context)

    /** Three 48 kHz samples make one at 16 kHz. */
    fun downsample(samples: ShortArray, count: Int): ByteArray {
        val out = ByteArray(count / 3 * 2)
        for (index in 0 until count / 3) {
            val value = (samples[index * 3] + samples[index * 3 + 1] + samples[index * 3 + 2]) / 3
            out[index * 2] = value.toByte()
            out[index * 2 + 1] = (value shr 8).toByte()
        }
        return out
    }
}

/**
 * One recognition of a stream of 16 kHz mono PCM. [write] the audio, then [finish]; results and the end arrive on the
 * main thread.
 */
@RequiresApi(33)
class Recognition(
    private val context: Context,
    private val language: String,
    private val onHeard: (Heard) -> Unit,
    private val onEnd: (error: Int?) -> Unit,
    private val create: (Context) -> SpeechRecognizer = { SpeechRecognizer.createOnDeviceSpeechRecognizer(it) },
) {
    private val main = Handler(Looper.getMainLooper())
    private val audio = LinkedBlockingQueue<ByteArray>()
    private val ended = AtomicBoolean()
    private var recognizer: SpeechRecognizer? = null
    private var writeEnd: ParcelFileDescriptor? = null
    private var readEnd: ParcelFileDescriptor? = null
    private var feeder: Thread? = null

    fun start() {
        val (read, write) = ParcelFileDescriptor.createPipe()
        writeEnd = write
        readEnd = read
        feeder = Thread({
            runCatching {
                ParcelFileDescriptor.AutoCloseOutputStream(write).use { out ->
                    while (true) {
                        val chunk = audio.take()
                        if (chunk.isEmpty()) break
                        out.write(chunk)
                    }
                }
            }
        }, "margin-recognition").also { it.start() }
        main.post {
            if (ended.get()) return@post
            try {
                val speech = create(context)
                recognizer = speech
                speech.setRecognitionListener(listener)
                // This only asks: the recognizer is handed [read] later, once it has connected, and Android crashes
                // the app if it is closed by then (#7284). So [close] closes it, after the recognizer is gone.
                speech.startListening(intent(read))
            } catch (_: Exception) {
                end(SpeechRecognizer.ERROR_CLIENT)
            }
        }
    }

    fun write(pcm: ByteArray) {
        if (!ended.get() && pcm.isNotEmpty()) audio.put(pcm)
    }

    /** No more audio: the last results follow. */
    fun finish() {
        audio.put(ByteArray(0))
    }

    fun cancel() {
        if (!ended.compareAndSet(false, true)) return
        close()
    }

    private fun end(error: Int?) {
        if (!ended.compareAndSet(false, true)) return
        close()
        onEnd(error)
    }

    private fun close() {
        audio.clear()
        audio.put(ByteArray(0))
        // A recognizer that stopped reading leaves the feeder blocked on a full pipe; closing both ends lets it go.
        runCatching { writeEnd?.close() }
        main.post {
            // Destroying also drops a start still waiting to be sent, so nothing reads [readEnd] after this.
            runCatching { recognizer?.destroy() }
            recognizer = null
            runCatching { readEnd?.close() }
        }
    }

    private fun intent(source: ParcelFileDescriptor) = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
        putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
        putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
        putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
        putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, source)
        putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
        putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
        putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, OnDevice.RATE)
        // Keep going past pauses until the audio ends.
        putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE)
        putExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING, RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY)
        if (Build.VERSION.SDK_INT >= 34) putExtra(RecognizerIntent.EXTRA_REQUEST_WORD_TIMING, true)
    }

    private fun report(results: Bundle?, isFinal: Boolean) {
        if (ended.get()) return
        val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
        onHeard(Heard(text, words(results), isFinal))
    }

    private fun words(results: Bundle?): List<TranscriptWord> {
        if (Build.VERSION.SDK_INT < 34 || results == null) return emptyList()
        val parts = results.getParcelableArrayList(SpeechRecognizer.RECOGNITION_PARTS, android.speech.RecognitionPart::class.java)
            .orEmpty()
        return parts.mapIndexed { index, part ->
            val start = part.timestampMillis
            val end = parts.getOrNull(index + 1)?.timestampMillis ?: (start + 400)
            TranscriptWord(part.formattedText ?: part.rawText, start, maxOf(start, minOf(end, start + 80L * part.rawText.length + 120)))
        }
    }

    private val listener = object : RecognitionListener {
        override fun onPartialResults(partialResults: Bundle?) = report(partialResults, isFinal = false)
        override fun onSegmentResults(segmentResults: Bundle) = report(segmentResults, isFinal = true)
        override fun onEndOfSegmentedSession() = end(null)
        override fun onResults(results: Bundle?) {
            report(results, isFinal = true)
            end(null)
        }
        override fun onError(error: Int) = end(error)
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}
    }
}
