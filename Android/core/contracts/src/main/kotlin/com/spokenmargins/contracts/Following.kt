package com.spokenmargins.contracts

import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.Serializable

@Serializable
data class FollowedSource(
    val id: String,
    val title: String,
    val feedURL: String,
    val artworkURL: String? = null,
    val quiet: Boolean = false,
    val newCount: Int = 0,
    val newestTitle: String? = null,
    val newestAt: String? = null,
)

@Serializable
data class FeedEpisode(
    val id: String,
    val sourceId: String,
    val title: String,
    val url: String? = null,
    val audioURL: String? = null,
    val artworkURL: String? = null,
    val summary: String? = null,
    val publishedAt: String? = null,
    val durationMs: Long? = null,
    val isNew: Boolean = false,
    /** Set once the entry is in the Library. */
    val itemId: String? = null,
)

@Serializable
data class SourceCandidate(val title: String, val feedURL: String, val author: String? = null, val artworkURL: String? = null)

interface FollowingRepository {
    /** Sorted by newest episode, quiet sources last. */
    val sources: Flow<List<FollowedSource>>

    fun episodes(sourceId: String): Flow<List<FeedEpisode>>
    suspend fun search(query: String): List<SourceCandidate>
    suspend fun follow(feedURL: String): FollowedSource
    suspend fun unfollow(sourceId: String)
    suspend fun setQuiet(sourceId: String, quiet: Boolean)
    suspend fun markSeen(sourceId: String)
    suspend fun refresh(force: Boolean = false)

    /** Puts an episode or post in the Library and returns its item id. */
    suspend fun addToLibrary(episodeId: String): String
    suspend fun importOpml(path: String): Int
    suspend fun exportOpml(): String
}
