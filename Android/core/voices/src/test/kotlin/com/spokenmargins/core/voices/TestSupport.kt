package com.spokenmargins.core.voices

import com.spokenmargins.bridge.SwiftCore
import kotlinx.serialization.Serializable
import java.io.File

internal val resources = File(System.getProperty("sm.resources")!!)
internal val kittenFolder = File(resources, "Kitten")

/** The assets as the app packs them: two iPhone folders and this module's own, flat. */
internal fun asset(name: String): String = listOf(File(resources, "VoiceCatalog"), File("src/main/assets"))
    .map { File(it, name) }.first { it.isFile }.readText()

@Serializable
private class Samples(val samples: FloatArray, val sampleRate: Int)

@Serializable
private class Range16(val start: Int, val end: Int)

@Serializable
private class Loudness(val lufs: Double? = null)

internal suspend fun swiftSpeechRange(samples: FloatArray, rate: Int): IntRange =
    SwiftCore.call<Samples, Range16>("speech.speechRange", Samples(samples, rate)).let { it.start until it.end }

/** SessionKit's BS.1770 meter. */
internal suspend fun loudness(samples: FloatArray, rate: Int): Double =
    SwiftCore.call<Samples, Loudness>("speech.loudness", Samples(samples, rate)).lufs!!

internal fun floatsOf(pcm: ShortArray) = FloatArray(pcm.size) { pcm[it] / 32767f }

/** Speaks each character as 50 ms of a tone and remembers what it was asked. */
internal class ScriptedModel(
    private val spoken: MutableList<String>,
    private val tag: String,
    private val fail: (String) -> Boolean = { false },
) : SpeechModel {
    var closed = false
    override suspend fun speak(text: String): Speech {
        check(!closed) { "used after close" }
        if (fail(text)) error("scripted failure")
        spoken += "$tag:$text"
        return Speech(FloatArray(text.length * 1_200) { if (it % 2 == 0) 0.25f else -0.25f }, 24_000)
    }

    override fun close() {
        closed = true
    }
}
