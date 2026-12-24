package com.spokenmargins.data.importing

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** What the page script hands back, turned into what Swift imports. The web view itself needs a phone. */
class PageReaderTest {
    private val requested = "https://example.com/essay"
    private fun capture(json: String) = PageReader.capture(requested, Json.parseToJsonElement(json))

    @Test fun aCaptureKeepsWhereThePageEndedUpAndWhoWroteIt() {
        val read = capture(
            """{"source":{"url":"https://example.com/moved","title":"On Tides","author":"R. Carson","publishedAt":null},"text":"The sea."}""",
        )!!
        assertEquals(requested, read.requestedURL)
        assertEquals("https://example.com/moved", read.url)
        assertEquals("R. Carson", read.author)
        assertNull(read.publishedAt)
    }

    @Test fun aPageWithNoTextIsNotACapture() {
        assertNull(capture("{}"))
        assertNull(capture("""{"source":{"url":"https://example.com"},"text":"   "}"""))
        assertNull(capture("null"))
    }
}
