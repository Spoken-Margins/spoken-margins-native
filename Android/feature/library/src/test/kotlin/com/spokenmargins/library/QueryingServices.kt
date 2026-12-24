package com.spokenmargins.library

import com.spokenmargins.contracts.LibraryListing
import com.spokenmargins.contracts.LibraryQuery
import com.spokenmargins.contracts.LibraryRepository
import com.spokenmargins.contracts.ListeningPlace
import com.spokenmargins.contracts.ListeningPlaces
import com.spokenmargins.contracts.ListeningSession
import com.spokenmargins.contracts.fakes.Samples
import com.spokenmargins.contracts.Services
import com.spokenmargins.contracts.fakes.FakeLibrary
import com.spokenmargins.contracts.fakes.FakeServices

/**
 * The fakes, with a `query` that does enough filtering for these screens' tests. The real rules are Swift's and are
 * tested there; here what matters is that the screen asks with the right query and draws the answer.
 */
class QueryingLibrary(val fake: FakeLibrary) : LibraryRepository by fake {
    val asked = mutableListOf<LibraryQuery>()

    override suspend fun query(query: LibraryQuery): LibraryListing {
        asked += query
        val matches = fake.items.value.filter { it.title.contains(query.query, ignoreCase = true) }
        val shown = matches.filter {
            when (query.listening) {
                LibraryQuery.Listening.Unfinished -> !it.finished
                LibraryQuery.Listening.Completed -> it.finished
                else -> true
            }
        }
        val hidden = if (query.listening == LibraryQuery.Listening.Unfinished) matches.count { it.finished } else 0
        return LibraryListing(shown, hidden)
    }
}

class QueryingServices(val fakes: FakeServices = FakeServices()) : Services by fakes {
    override val library = QueryingLibrary(fakes.library)
    override val places = object : ListeningPlaces {
        override suspend fun place(itemId: String) = ListeningPlace()
        override suspend fun save(itemId: String, sessionId: String?, mediaTimeMs: Long?, charStart: Int?, durationMs: Long?, speed: Float?, ended: Boolean) =
            ListeningPlace()
        override suspend fun sessions(itemId: String) =
            listOf(ListeningSession("s1", updatedAt = "2026-12-01T10:00:00Z", percent = 60, mediaTimeMs = 1_500_000, marginCount = 2))
                .takeIf { itemId == Samples.episode.id }.orEmpty()
    }
}
