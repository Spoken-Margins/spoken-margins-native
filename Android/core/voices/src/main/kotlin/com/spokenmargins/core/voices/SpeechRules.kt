package com.spokenmargins.core.voices

import com.spokenmargins.bridge.SwiftCore
import kotlinx.serialization.Serializable

/** The Swift side: how a text is cut and how each word is said. See `SpeechHandlers.swift`. */
internal object SpeechRules {
    @Serializable
    data class Chunk(
        val charStart: Int,
        val charEnd: Int,
        val text: String,
        val pauseMs: Int,
        val note: String? = null,
        val cue: Boolean = false,
        val noteEnds: Boolean = false,
    )

    @Serializable
    data class Plan(val chunks: List<Chunk>, val next: Int? = null)

    @Serializable
    private data class PlanInput(
        val text: String,
        val charStart: Int,
        val skip: Int,
        val limit: Int,
        val footnotes: String?,
        val heard: List<String>,
        val note: String?,
        val itemId: String?,
    )

    suspend fun plan(
        text: String,
        charStart: Int,
        skip: Int = 0,
        limit: Int = 100,
        footnotes: String? = null,
        heard: List<String> = emptyList(),
        note: String? = null,
        itemId: String? = null,
    ): Plan = SwiftCore.call("speech.plan", PlanInput(text, charStart, skip, limit, footnotes, heard, note, itemId))

    @Serializable
    class Chime(val samples: ShortArray, val sampleRate: Int, val leadInMs: Int)

    suspend fun chime(): Chime = SwiftCore.call("speech.chime", Empty())

    @Serializable
    class KittenInput(val assets: String, val text: String)

    @Serializable
    class KittenIds(val ids: LongArray, val styleRow: Int)

    suspend fun kitten(assets: String, text: String): KittenIds = SwiftCore.call("speech.kitten", KittenInput(assets, text))

    @Serializable
    private class SupertonicInput(val indexer: String, val text: String)

    @Serializable
    private class SupertonicIds(val ids: LongArray)

    suspend fun supertonic(indexer: String, text: String): LongArray =
        SwiftCore.call<SupertonicInput, SupertonicIds>("speech.supertonic", SupertonicInput(indexer, text)).ids

    @Serializable
    private class KokoroInput(val voice: String, val kitten: String, val text: String)

    @Serializable
    class KokoroPiece(val ids: LongArray, val pauseMs: Int)

    @Serializable
    private class KokoroPieces(val pieces: List<KokoroPiece>)

    suspend fun kokoro(voice: String, kitten: String, text: String): List<KokoroPiece> =
        SwiftCore.call<KokoroInput, KokoroPieces>("speech.kokoro", KokoroInput(voice, kitten, text)).pieces

    @Serializable
    private class Folder(val folder: String)

    @Serializable
    private class Empty

    suspend fun prepareKokoro(folder: String) {
        SwiftCore.call<Folder, Empty>("speech.prepareKokoro", Folder(folder))
    }

    suspend fun forget(folder: String) {
        SwiftCore.call<Folder, Empty>("speech.forget", Folder(folder))
    }

    @Serializable
    private class CatalogInput(val json: String)

    @Serializable
    class CatalogFile(val path: String, val byteCount: Long, val sha256: String, val sources: List<String>, val content: String? = null)

    @Serializable
    class CatalogVoice(val id: String, val version: String, val downloadBytes: Long, val files: List<CatalogFile>)

    @Serializable
    private class Catalog(val voices: List<CatalogVoice>)

    suspend fun catalog(json: String): List<CatalogVoice> =
        SwiftCore.call<CatalogInput, Catalog>("speech.catalog", CatalogInput(json)).voices
}
