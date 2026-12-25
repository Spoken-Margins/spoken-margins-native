package com.spokenmargins.importing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Another app picks the name a shared file arrives under. */
class IncomingFilesTest {
    @Test fun namesCannotLeaveTheirFolderOrBeEmpty() {
        val table = listOf(
            "report.pdf" to "report.pdf",
            "../../databases/library.sqlite" to "library.sqlite",
            "a\\b\\c.txt" to "c.txt",
            "..hidden" to "hidden",
            "  spaced name .md  " to "spaced name .md",
            "tab\tand\u0000nul.txt" to "tabandnul.txt",
            "Müller — №1 🌊.epub" to "Müller — №1 🌊.epub",
            "" to "Shared file",
            ".." to "Shared file",
            "folder/" to "Shared file",
            null to "Shared file",
        )
        for ((given, expected) in table) assertEquals("for $given", expected, IncomingFiles.safeName(given))
    }

    @Test fun aVeryLongNameIsShortenedAndKeepsItsExtension() {
        val name = IncomingFiles.safeName("長".repeat(300) + ".pdf")
        assertTrue(name.toByteArray().size <= 200)
        assertTrue(name.endsWith(".pdf"))
    }
}
