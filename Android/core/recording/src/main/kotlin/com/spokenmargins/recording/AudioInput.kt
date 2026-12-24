package com.spokenmargins.recording

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaRecorder

/** A running microphone. */
interface AudioInput {
    /** False once the microphone stopped by itself. */
    val running: Boolean

    /** Stops and returns after the last frame has been handed over. */
    fun stop()

    fun interface Factory {
        /** Starts recording. [onPcm] gets 48 kHz mono samples and [onFrame] the AAC frames made from them. */
        fun start(onPcm: (ShortArray, Int) -> Unit, onFrame: (ByteArray) -> Unit): AudioInput
    }
}

/** The phone's microphone through Android's AAC encoder. */
class MicrophoneInput private constructor(
    private val recorder: AudioRecord,
    private val encoder: MediaCodec,
    private val onPcm: (ShortArray, Int) -> Unit,
    private val onFrame: (ByteArray) -> Unit,
) : AudioInput {
    @Volatile private var stopping = false
    @Volatile override var running = true
        private set
    private val thread = Thread(::pump, "margin-microphone")

    private fun pump() {
        val samples = ShortArray(2048)
        val info = MediaCodec.BufferInfo()
        var fed = 0L
        try {
            while (!stopping) {
                val count = recorder.read(samples, 0, samples.size)
                if (count < 0) break
                if (count == 0) continue
                onPcm(samples, count)
                var offset = 0
                while (offset < count) {
                    val index = encoder.dequeueInputBuffer(10_000)
                    if (index >= 0) {
                        val buffer = encoder.getInputBuffer(index)!!
                        buffer.clear()
                        val part = minOf(count - offset, buffer.remaining() / 2)
                        buffer.order(java.nio.ByteOrder.nativeOrder()).asShortBuffer().put(samples, offset, part)
                        encoder.queueInputBuffer(index, 0, part * 2, fed * 1_000_000 / M4a.SAMPLE_RATE, 0)
                        offset += part
                        fed += part
                    }
                    drain(info, 0)
                }
                drain(info, 0)
            }
            val last = encoder.dequeueInputBuffer(100_000)
            if (last >= 0) {
                encoder.queueInputBuffer(last, 0, 0, fed * 1_000_000 / M4a.SAMPLE_RATE, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                drain(info, 100_000)
            }
        } catch (_: IllegalStateException) {
            // The system took the microphone or the codec away. What arrived is already on disk.
        } finally {
            running = false
        }
    }

    private fun drain(info: MediaCodec.BufferInfo, timeoutUs: Long) {
        while (true) {
            val index = encoder.dequeueOutputBuffer(info, timeoutUs)
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) continue
            if (index < 0) return
            if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                val buffer = encoder.getOutputBuffer(index)!!
                buffer.position(info.offset)
                onFrame(ByteArray(info.size).also { buffer.get(it) })
            }
            encoder.releaseOutputBuffer(index, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
        }
    }

    override fun stop() {
        stopping = true
        thread.join(2_000)
        runCatching { recorder.stop() }
        recorder.release()
        runCatching { encoder.stop() }
        encoder.release()
    }

    companion object : AudioInput.Factory {
        @SuppressLint("MissingPermission") // The caller holds it: see MarginRecorder.start.
        override fun start(onPcm: (ShortArray, Int) -> Unit, onFrame: (ByteArray) -> Unit): AudioInput {
            val minimum = AudioRecord.getMinBufferSize(M4a.SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val recorder = AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION, M4a.SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, maxOf(minimum, M4a.SAMPLE_RATE))
            val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, M4a.SAMPLE_RATE, 1).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, 96_000)
            }
            var encoder: MediaCodec? = null
            try {
                check(recorder.state == AudioRecord.STATE_INITIALIZED) { "The microphone isn't available." }
                encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
                encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                encoder.start()
                recorder.startRecording()
                check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "Another app is using the microphone." }
            } catch (error: Exception) {
                recorder.release()
                encoder?.release()
                throw error
            }
            return MicrophoneInput(recorder, encoder, onPcm, onFrame).also { it.thread.start() }
        }
    }
}
