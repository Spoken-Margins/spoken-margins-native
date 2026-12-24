package com.spokenmargins.core.voices

import android.content.Context
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/** The phone's own speech engine. */
internal interface SystemSpeech {
    /** The voices that speak English on this phone without the network: engine name to a name to show. */
    val voices: StateFlow<List<Pair<String, String>>>
    suspend fun speak(text: String, voice: String?): Speech
}

internal class AndroidSystemSpeech(context: Context) : SystemSpeech {
    private val context = context.applicationContext
    private val found = MutableStateFlow<List<Pair<String, String>>>(emptyList())
    override val voices: StateFlow<List<Pair<String, String>>> = found
    private val pending = ConcurrentHashMap<String, CompletableDeferred<Unit>>()
    private val ready = CompletableDeferred<Unit>()

    private val engine: TextToSpeech by lazy {
        TextToSpeech(this.context) { status ->
            if (status == TextToSpeech.SUCCESS) ready.complete(Unit)
            else ready.completeExceptionally(IOException("This phone has no speech engine."))
        }.apply {
            setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(id: String) = Unit
                override fun onDone(id: String) { pending.remove(id)?.complete(Unit) }

                @Deprecated("Deprecated in Java")
                override fun onError(id: String) { pending.remove(id)?.completeExceptionally(IOException("The phone's voice failed.")) }
            })
        }
    }

    /** Asks the engine what it has. It answers later, so the list fills in after. */
    suspend fun load() {
        engine
        ready.await()
        found.value = runCatching { engine.voices.orEmpty() }.getOrDefault(emptySet())
            .filter { it.locale.language == "en" && !it.isNetworkConnectionRequired && TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features }
            .sortedWith(compareBy({ it.locale.country != java.util.Locale.getDefault().country }, { it.locale.country }, { it.name }))
            .groupBy { it.locale }
            .flatMap { (locale, voices) ->
                voices.mapIndexed { index, voice -> voice.name to "${locale.getDisplayCountry(java.util.Locale.US).ifEmpty { "English" }} ${index + 1}" }
            }
    }

    override suspend fun speak(text: String, voice: String?): Speech {
        engine
        ready.await()
        engine.voices.orEmpty().firstOrNull { it.name == voice }?.let { engine.voice = it } ?: engine.setVoice(engine.defaultVoice)
        val id = UUID.randomUUID().toString()
        val file = File(context.cacheDir, "system-voice-$id.wav")
        val done = CompletableDeferred<Unit>()
        pending[id] = done
        try {
            if (engine.synthesizeToFile(text, Bundle(), file, id) != TextToSpeech.SUCCESS) throw IOException("The phone's voice refused the text.")
            done.await()
            return Wav.read(file.readBytes())
        } finally {
            pending.remove(id)
            file.delete()
        }
    }
}

internal object Wav {
    /** 16-bit or 8-bit PCM, any number of channels, folded to mono. */
    fun read(bytes: ByteArray): Speech {
        val data = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        fun tag(at: Int) = String(bytes, at, 4, Charsets.US_ASCII)
        if (bytes.size < 12 || tag(0) != "RIFF" || tag(8) != "WAVE") throw IOException("Not a sound file.")
        var at = 12
        var channels = 1
        var rate = 0
        var bits = 16
        while (at + 8 <= bytes.size) {
            val name = tag(at)
            val size = data.getInt(at + 4)
            val body = at + 8
            if (name == "fmt ") {
                channels = data.getShort(body + 2).toInt()
                rate = data.getInt(body + 4)
                bits = data.getShort(body + 14).toInt()
            } else if (name == "data") {
                if (rate <= 0 || channels <= 0 || bits !in setOf(8, 16)) throw IOException("An unknown kind of sound file.")
                // Some engines leave the size unset when they stream the file.
                val length = if (size <= 0 || body + size > bytes.size) bytes.size - body else size
                val width = channels * bits / 8
                val samples = FloatArray(length / width) { frame ->
                    var sum = 0f
                    for (channel in 0 until channels) {
                        val offset = body + frame * width + channel * bits / 8
                        sum += if (bits == 16) data.getShort(offset) / 32768f else ((bytes[offset].toInt() and 0xff) - 128) / 128f
                    }
                    sum / channels
                }
                return Speech(samples, rate)
            }
            at = body + size.coerceAtLeast(0) + (size and 1)
        }
        throw IOException("A sound file with no sound.")
    }
}
