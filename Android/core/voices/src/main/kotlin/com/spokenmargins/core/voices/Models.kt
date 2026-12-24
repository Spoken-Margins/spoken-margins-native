package com.spokenmargins.core.voices

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.LongBuffer
import java.util.Random
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.ensureActive

/** One on-device voice, loaded. Not thread safe: the engine renders one piece at a time. */
interface SpeechModel : AutoCloseable {
    /** The speech for one chunk's text, silence trimmed. */
    suspend fun speak(text: String): Speech
}

internal val environment: OrtEnvironment by lazy { OrtEnvironment.getEnvironment() }

/** Two threads, as on iPhone: nearly as fast as every core, and the rest of the phone stays free. */
internal fun session(model: File, optimize: OrtSession.SessionOptions.OptLevel = OrtSession.SessionOptions.OptLevel.ALL_OPT): OrtSession = OrtSession.SessionOptions().use { options ->
    options.setIntraOpNumThreads(2)
    options.setOptimizationLevel(optimize)
    // Idle threads that spin keep the CPU warm between chunks.
    options.addConfigEntry("session.intra_op.allow_spinning", "0")
    environment.createSession(model.path, options)
}

internal fun floats(data: FloatArray, vararg shape: Long): OnnxTensor = OnnxTensor.createTensor(environment, FloatBuffer.wrap(data), shape)

internal fun longs(data: LongArray, vararg shape: Long): OnnxTensor = OnnxTensor.createTensor(environment, LongBuffer.wrap(data), shape)

/** Runs a graph, closes the tensors it was given, and hands back one output as floats. */
internal fun OrtSession.floatsOut(output: String, inputs: Map<String, OnnxTensor>): FloatArray = try {
    run(inputs, setOf(output)).use { result ->
        val tensor = result.get(0) as OnnxTensor
        val buffer = tensor.floatBuffer
        FloatArray(buffer.remaining()).also { buffer.get(it) }
    }
} finally {
    inputs.values.forEach { it.close() }
}

internal fun littleEndianFloats(file: File): FloatArray {
    val buffer = ByteBuffer.wrap(file.readBytes()).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
    return FloatArray(buffer.remaining()).also { buffer.get(it) }
}

/** The bundled voice: KittenTTS nano 0.8, "Jasper". A port of `KittenNarrationRenderer`. */
class KittenModel(private val folder: File) : SpeechModel {
    private val model = session(File(folder, "kitten_tts_nano_v0_8.onnx"))
    private val styles = littleEndianFloats(File(folder, "voice.f32")).also {
        require(it.size == STYLE_ROWS * STYLE_WIDTH) { "Kitten's voice file is damaged." }
    }

    override suspend fun speak(text: String): Speech {
        val input = SpeechRules.kitten(folder.path, text)
        val wave = model.floatsOut(
            "waveform",
            mapOf(
                "input_ids" to longs(input.ids, 1, input.ids.size.toLong()),
                "style" to floats(styles.copyOfRange(input.styleRow * STYLE_WIDTH, (input.styleRow + 1) * STYLE_WIDTH), 1, STYLE_WIDTH.toLong()),
                "speed" to floats(floatArrayOf(SPEED), 1),
            ),
        )
        check(wave.size > TAIL) { "Kitten made no audio." }
        // The model ends every waveform with this much to cut, as Kitten's own wrapper does.
        val kept = wave.copyOf(wave.size - TAIL)
        Audio.check(kept)
        return Speech(Audio.trimSilence(kept, RATE), RATE)
    }

    override fun close() = model.close()

    private companion object {
        const val RATE = 24_000
        const val TAIL = 5_000
        const val SPEED = 0.8f
        const val STYLE_ROWS = 400
        const val STYLE_WIDTH = 256
    }
}

/**
 * Supertonic 3, James (M2) and Lily (F2): the four ONNX calls of `SupertonicRuntime.swift`. The text rules stay in Swift.
 * [noise] is the model's starting point, a standard normal sample per latent value.
 */
class SupertonicModel(
    private val folder: File,
    voice: String,
    private val noise: (Int) -> FloatArray = ::gaussian,
) : SpeechModel {
    @Serializable
    private class Autoencoder(val sample_rate: Int, val base_chunk_size: Int)

    @Serializable
    private class TextToLatent(val chunk_compress_factor: Int, val latent_dim: Int)

    @Serializable
    private class Config(val ae: Autoencoder, val ttl: TextToLatent)

    @Serializable
    private class Component(val data: JsonElement, val dims: List<Long>)

    @Serializable
    private class Style(val style_ttl: Component, val style_dp: Component)

    private val onnx = File(folder, "onnx")
    private val config: Config = json.decodeFromString(File(onnx, "tts.json").readText())
    private val indexer = File(onnx, "unicode_indexer.json").path
    private val style: Style = json.decodeFromString(File(folder, "voice_styles/$voice.json").readText())
    private val ttl = flatten(style.style_ttl.data)
    private val dp = flatten(style.style_dp.data)
    private val sessions = mutableListOf<OrtSession>()
    private fun open(name: String) = session(File(onnx, "$name.onnx")).also(sessions::add)
    private val durations: OrtSession
    private val encoder: OrtSession
    private val estimator: OrtSession
    private val vocoder: OrtSession

    init {
        try {
            durations = open("duration_predictor")
            encoder = open("text_encoder")
            estimator = open("vector_estimator")
            vocoder = open("vocoder")
        } catch (e: Exception) {
            close()
            throw e
        }
    }

    override suspend fun speak(text: String): Speech {
        val ids = SpeechRules.supertonic(indexer, text)
        val length = ids.size.toLong()
        val rate = config.ae.sample_rate
        fun idTensor() = longs(ids, 1, length)
        fun textMask() = floats(FloatArray(ids.size) { 1f }, 1, 1, length)

        val seconds = durations.floatsOut(
            "duration",
            mapOf("text_ids" to idTensor(), "style_dp" to floats(dp, *style.style_dp.dims.toLongArray()), "text_mask" to textMask()),
        )[0]
        val samples = (rate * seconds).toInt()
        check(samples > 0) { "Supertonic made no audio." }
        coroutineContext.ensureActive()

        // The text embedding's shape is the model's own, so it is taken from its output.
        val embedding: FloatArray
        val embeddingShape: LongArray
        val encoderInputs = mapOf("text_ids" to idTensor(), "style_ttl" to floats(ttl, *style.style_ttl.dims.toLongArray()), "text_mask" to textMask())
        try {
            encoder.run(encoderInputs, setOf("text_emb")).use { result ->
                val tensor = result.get(0) as OnnxTensor
                embeddingShape = tensor.info.shape
                embedding = FloatArray(tensor.floatBuffer.remaining()).also { tensor.floatBuffer.get(it) }
            }
        } finally {
            encoderInputs.values.forEach { it.close() }
        }

        val chunk = config.ae.base_chunk_size * config.ttl.chunk_compress_factor
        val latentLength = (samples + chunk - 1) / chunk
        val dimension = config.ttl.latent_dim * config.ttl.chunk_compress_factor
        var latent = noise(dimension * latentLength)
        val latentShape = longArrayOf(1, dimension.toLong(), latentLength.toLong())
        for (step in 0 until STEPS) {
            coroutineContext.ensureActive()
            latent = estimator.floatsOut(
                "denoised_latent",
                mapOf(
                    "noisy_latent" to floats(latent, *latentShape),
                    "text_emb" to floats(embedding, *embeddingShape),
                    "style_ttl" to floats(ttl, *style.style_ttl.dims.toLongArray()),
                    "latent_mask" to floats(FloatArray(latentLength) { 1f }, 1, 1, latentLength.toLong()),
                    "text_mask" to textMask(),
                    "current_step" to floats(floatArrayOf(step.toFloat()), 1),
                    "total_step" to floats(floatArrayOf(STEPS.toFloat()), 1),
                ),
            )
        }
        val wave = vocoder.floatsOut("wav_tts", mapOf("latent" to floats(latent, *latentShape)))
        val kept = wave.copyOf(minOf(wave.size, samples))
        Audio.check(kept)
        return Speech(Audio.trimSilence(kept, rate), rate)
    }

    override fun close() {
        sessions.forEach { it.close() }
        sessions.clear()
    }

    private companion object {
        const val STEPS = 8
        val json = Json { ignoreUnknownKeys = true }

        fun flatten(element: JsonElement): FloatArray {
            val out = ArrayList<Float>(16_384)
            fun walk(e: JsonElement) {
                if (e is JsonArray) e.jsonArray.forEach(::walk) else out.add(e.jsonPrimitive.content.toFloat())
            }
            walk(element)
            return out.toFloatArray()
        }

        private val random = Random()
        fun gaussian(count: Int) = FloatArray(count) { random.nextGaussian().toFloat() }
    }
}

/** Kokoro-82M, "Heart": the ONNX build, where the iPhone runs the Core ML one. Words are said by the same front end. */
class KokoroModel(private val folder: File, private val kitten: File, voice: String = "af_heart") : SpeechModel {
    // ONNX Runtime 1.28.0 crashes (SIGSEGV) opening this model with its last, layout optimizations on.
    private val model = session(File(folder, "onnx/model.onnx"), OrtSession.SessionOptions.OptLevel.EXTENDED_OPT)
    private val styles = littleEndianFloats(File(folder, "voices/$voice.bin"))

    override suspend fun speak(text: String): Speech {
        val parts = mutableListOf<FloatArray>()
        for (piece in SpeechRules.kokoro(folder.path, kitten.path, text)) {
            coroutineContext.ensureActive()
            // One style row for each token count, boundaries left out.
            val row = (piece.ids.size - 2).coerceIn(0, styles.size / STYLE_WIDTH - 1)
            val wave = model.floatsOut(
                model.outputNames.first(),
                mapOf(
                    "input_ids" to longs(piece.ids, 1, piece.ids.size.toLong()),
                    "style" to floats(styles.copyOfRange(row * STYLE_WIDTH, (row + 1) * STYLE_WIDTH), 1, STYLE_WIDTH.toLong()),
                    "speed" to floats(floatArrayOf(1f), 1),
                ),
            )
            Audio.check(wave)
            parts += Audio.trimSilence(wave, RATE)
            parts += FloatArray(RATE * piece.pauseMs / 1000)
        }
        check(parts.isNotEmpty()) { "Kokoro had nothing to say." }
        // The engine adds the chunk's own pause after the last piece.
        return Speech(Audio.join(parts.dropLast(1)), RATE)
    }

    override fun close() = model.close()

    private companion object {
        const val RATE = 24_000
        const val STYLE_WIDTH = 256
    }
}
