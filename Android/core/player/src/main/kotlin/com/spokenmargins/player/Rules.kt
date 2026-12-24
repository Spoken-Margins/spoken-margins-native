package com.spokenmargins.player

import com.spokenmargins.bridge.SwiftCore
import kotlinx.serialization.Serializable

/** The iPhone app's playback rules. [CoreRules] asks the Swift core; nothing here is decided twice. */
interface PlaybackRules {
    suspend fun constants(): Constants

    /** The UTF-16 offset of the sentence holding [offset]. */
    suspend fun sentenceStart(text: String, offset: Int): Int
    /** Where Back or Forward lands in text, by "sentence", "paragraph" or "section". */
    suspend fun textSkip(text: String, offset: Int, unit: String, forward: Boolean): Int
    suspend fun interruptionStepBackMs(pausedMs: Long): Long
    suspend fun sleepPhase(remainingMs: Long?, chapter: Int?, chapterStartsMs: List<Long>, positionMs: Long): SleepPhase

    @Serializable
    data class Constants(val mediaStepBackMs: Long, val finishedPercent: Int, val atEndPercent: Int, val reviewLeadInMs: Long, val chimeWav: String, val sleepWarningWav: String)

    @Serializable
    data class SleepPhase(val phase: String, val volume: Float)
}

object CoreRules : PlaybackRules {
    @Serializable private data class Sentence(val text: String, val offset: Int)
    @Serializable private data class Offset(val offset: Int)
    @Serializable private data class Skip(val text: String, val offset: Int, val unit: String, val forward: Boolean)
    @Serializable private data class Pause(val pausedMs: Long)
    @Serializable private data class Step(val stepBackMs: Long)
    @Serializable private data class Sleep(val remainingMs: Long?, val chapter: Int?, val chapterStartsMs: List<Long>, val positionMs: Long)

    private var constants: PlaybackRules.Constants? = null

    override suspend fun constants() = constants ?: SwiftCore.call<PlaybackRules.Constants>("player.rules").also { constants = it }

    override suspend fun sentenceStart(text: String, offset: Int) =
        SwiftCore.call<Sentence, Offset>("player.sentenceStart", Sentence(text, offset)).offset

    override suspend fun textSkip(text: String, offset: Int, unit: String, forward: Boolean) =
        SwiftCore.call<Skip, Offset>("player.textSkip", Skip(text, offset, unit, forward)).offset

    override suspend fun interruptionStepBackMs(pausedMs: Long) =
        SwiftCore.call<Pause, Step>("player.interruptionStepBack", Pause(pausedMs)).stepBackMs

    override suspend fun sleepPhase(remainingMs: Long?, chapter: Int?, chapterStartsMs: List<Long>, positionMs: Long): PlaybackRules.SleepPhase =
        SwiftCore.call("player.sleepPhase", Sleep(remainingMs, chapter, chapterStartsMs, positionMs))
}
