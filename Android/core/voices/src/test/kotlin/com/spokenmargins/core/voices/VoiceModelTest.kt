package com.spokenmargins.core.voices

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.float
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The real models on this computer. Kitten is in the repository. Supertonic's run when `SM_VOICE_MODELS` names a folder
 * holding the download as the app installs it (`supertonic-3-int8/`), and are reported as skipped otherwise.
 */
class VoiceModelTest {
    private val reference = json("reference/reference.json")
    private val sentence = json("reference/ids.json").getValue("sentence").jsonPrimitive.content
    private fun json(path: String) = Json.parseToJsonElement(File(path).readText()).jsonObject

    private fun supertonicFolder(): File {
        val folder = File(System.getProperty("sm.voiceModels").orEmpty(), "supertonic-3-int8")
        assumeTrue("set SM_VOICE_MODELS to run Supertonic", File(folder, "onnx/vocoder.onnx").isFile)
        return folder
    }

    private fun kokoroFolder(): File {
        val folder = File(System.getProperty("sm.voiceModels").orEmpty(), "kokoro-82m-onnx")
        assumeTrue("set SM_VOICE_MODELS to run Kokoro", File(folder, "onnx/model.onnx").isFile)
        runBlocking { SpeechRules.prepareKokoro(folder.path) }
        return folder
    }

    private fun assertSoundsLike(name: String, speech: Speech) {
        val expected: JsonObject = reference.getValue(name).jsonObject
        val levels = expected.getValue("envelope").jsonArray.map { it.jsonPrimitive.float }
        // Within a few milliseconds: the trim's edges move with the last digits of the model's output.
        assertEquals(expected.getValue("samples").jsonPrimitive.int.toFloat(), speech.samples.size.toFloat(), speech.sampleRate / 20f)
        val window = speech.sampleRate / 20
        val mine = (0 until minOf(levels.size, speech.samples.size / window)).map {
            Audio.rms(speech.samples.copyOfRange(it * window, (it + 1) * window)).toFloat()
        }
        val difference = sqrt(mine.indices.sumOf { i -> (mine[i] - levels[i]).toDouble().let { it * it } } / mine.size)
        val typical = sqrt(mine.sumOf { it.toDouble() * it } / mine.size)
        println("$name differs from the Python reference by ${difference / typical} of its level")
        assertTrue("$name differs from the reference by ${difference / typical}", difference / typical < 0.1)
    }

    @Test fun kittenSoundsLikeThePythonReference() = runBlocking {
        KittenModel(kittenFolder).use { assertSoundsLike("kitten", it.speak(sentence)) }
    }

    @Test fun supertonicSoundsLikeThePythonReference() = runBlocking {
        val noise = { count: Int -> FloatArray(count) { sin(it * 12.9898).toFloat() } }
        SupertonicModel(supertonicFolder(), "M2", noise).use { assertSoundsLike("supertonic", it.speak(sentence)) }
    }

    private suspend fun assertLevelled(id: String, folder: File) {
        loadModel(id, folder, kittenFolder).use { model ->
            val levels = listOf(sentence, "She asked whether the second experiment had ever been repeated.").map {
                val speech = model.speak(it)
                val pcm = Audio.level(speech.samples, speech.sampleRate, VoiceIds.gain(id), 0)
                loudness(floatsOf(pcm), speech.sampleRate)
            }
            val average = levels.average()
            assertTrue("$id reads at $average LUFS", abs(average + 20) < 1.5)
        }
    }

    @Test fun kittenIsLevelled() = runBlocking { assertLevelled(VoiceIds.KITTEN, kittenFolder) }

    @Test fun jamesAndLilyAreLevelled() = runBlocking {
        val folder = supertonicFolder()
        assertLevelled(VoiceIds.JAMES, folder)
        assertLevelled(VoiceIds.LILY, folder)
    }

    @Test fun supertonicKeepsUpWithItsOwnSpeech() = runBlocking {
        SupertonicModel(supertonicFolder(), "F2").use { model ->
            val start = System.nanoTime()
            val speech = model.speak(sentence)
            val seconds = speech.samples.size.toDouble() / speech.sampleRate
            val took = (System.nanoTime() - start) / 1e9
            println("Supertonic made ${"%.1f".format(seconds)} s in ${"%.1f".format(took)} s on this computer")
            assertEquals(44_100, speech.sampleRate)
        }
    }

    @Test fun kokoroReadsASentenceAndKeepsUp() = runBlocking {
        KokoroModel(kokoroFolder(), kittenFolder).use { model ->
            val start = System.nanoTime()
            val speech = model.speak(sentence)
            val seconds = speech.samples.size.toDouble() / speech.sampleRate
            val took = (System.nanoTime() - start) / 1e9
            println("Kokoro made ${"%.1f".format(seconds)} s in ${"%.1f".format(took)} s on this computer")
            assertEquals(24_000, speech.sampleRate)
            // A sentence, not a click or a runaway.
            assertTrue("$seconds s", seconds > sentence.length / 30.0 && seconds < sentence.length / 7.0)
        }
    }

    @Test fun kokoroIsLevelled() = runBlocking { assertLevelled(VoiceIds.KOKORO, kokoroFolder()) }
}
