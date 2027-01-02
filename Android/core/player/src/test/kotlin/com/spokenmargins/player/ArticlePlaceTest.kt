package com.spokenmargins.player

import com.spokenmargins.contracts.ListeningPlace
import com.spokenmargins.contracts.fakes.Samples
import org.junit.Assert.assertEquals
import org.junit.Test

/** An article carries on from where the listener left it, as a recording does (audit 2027-01-02). */
class ArticlePlaceTest {
    private val article = Samples.article.id

    @Test fun anArticleStartsFromThePlayersOwnSavedPlace() = rigTest(MemoryStore().apply {
        places[Samples.article.id] = SavedPlace(charStart = 40)
    }) {
        engine.play(article)
        pass(0)
        assertEquals(40, (transport.source as Source.Narrated).charStart)
    }

    @Test fun anArticleStartsFromTheLibrarysPlace() = rigTest(withPlaces = true) {
        places.open[article] = ListeningPlace("on-phone", charStart = 40)
        engine.play(article)
        pass(0)
        assertEquals(40, (transport.source as Source.Narrated).charStart)
    }
}
