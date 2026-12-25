package com.spokenmargins.importing

import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

@RunWith(RobolectricTestRunner::class)
class ImportInboxTest {
    @Test fun failuresSurviveAndALinkIsListedOnceNewestFirst() {
        val context = RuntimeEnvironment.getApplication()
        ImportInbox(context).apply {
            failed("https://example.com/a", "first")
            failed("https://example.com/b", "second")
            failed("https://example.com/a", "again")
        }
        assertEquals(
            listOf(FailedLink("https://example.com/a", "again"), FailedLink("https://example.com/b", "second")),
            ImportInbox(context).links.value,
        )
        ImportInbox(context).remove("https://example.com/a")
        assertEquals(listOf("https://example.com/b"), ImportInbox(context).links.value.map { it.url })
    }
}
