package com.spokenmargins.player

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

/** Where the listener is in one item. Text items are placed by [charStart]; the time is only a clock. */
@Serializable
data class SavedPlace(val positionMs: Long = 0, val charStart: Int? = null, val durationMs: Long = 0, val finished: Boolean = false)

/**
 * The player's own memory across launches: what was loaded, Up Next and the speed, in a small file of its own outside
 * the database. Places are kept here too, for a listen the Library couldn't be told about; `ListeningPlaces` comes first.
 */
interface PlaceStore {
    fun place(itemId: String): SavedPlace?
    fun savePlace(itemId: String, place: SavedPlace)
    var lastItemId: String?
    var queue: List<String>

    /** Null until the listener changes it, so the Settings default applies. */
    var speed: Float?
}

class FilePlaceStore(private val file: File) : PlaceStore {
    @Serializable
    private data class Data(
        val places: Map<String, SavedPlace> = emptyMap(), val lastItemId: String? = null,
        val queue: List<String> = emptyList(), val speed: Float? = null,
    )

    private val json = Json { ignoreUnknownKeys = true }
    private var data = runCatching { json.decodeFromString<Data>(file.readText()) }.getOrDefault(Data())

    override fun place(itemId: String) = data.places[itemId]
    override fun savePlace(itemId: String, place: SavedPlace) = write(data.copy(places = data.places + (itemId to place)))
    override var lastItemId: String?
        get() = data.lastItemId
        set(value) = write(data.copy(lastItemId = value))
    override var queue: List<String>
        get() = data.queue
        set(value) = write(data.copy(queue = value))
    override var speed: Float?
        get() = data.speed
        set(value) = write(data.copy(speed = value))

    private fun write(next: Data) {
        if (next == data) return
        data = next
        file.parentFile?.mkdirs()
        val temporary = File(file.path + ".tmp")
        temporary.writeText(json.encodeToString(next))
        temporary.renameTo(file) // atomic, so a killed process leaves the old file or the new one
    }
}
