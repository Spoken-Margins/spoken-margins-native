package com.spokenmargins.contracts.fakes

import com.spokenmargins.contracts.*

/** Sample outlines for [Samples.episode] and [Samples.article]. */
class FakeMaps : ListeningMaps {
    val outlines = mutableMapOf(
        Samples.episode.id to ItemOutline(
            overview = "How salt shaped money, roads and empires.",
            chapters = listOf(
                MapChapter("c1", "Before money", startMs = 0),
                MapChapter("c2", "The salt roads", "How salt moved, and who taxed it.", startMs = 640_000),
                MapChapter("c3", "Salt and empire", startMs = 1_500_000),
            ),
        ),
        Samples.article.id to ItemOutline(
            chapters = listOf(
                MapChapter("a1", "Tides and timekeeping", charStart = 0),
                MapChapter("a2", "The sea was the first clock", charStart = 23),
            ),
            elements = listOf(
                SourceElement("footnote.1", "cited_footnote", 23, "Footnote 1", altText = "Pilots kept their own tide tables."),
                SourceElement("p1", "picture", 23, "A tide clock on a harbour wall", url = "https://example.com/clock.jpg"),
                SourceElement("l1", "link", 86, "read it well", url = "https://www.example.com/pilots", host = "example.com"),
                SourceElement("t1", "table", 86, "Port · High water", rows = listOf(listOf("Port", "High water"), listOf("Dover", "11:10"))),
            ),
            canPaste = true,
        ),
    )
    var skimPlan: SkimPlan? = null
    val pasted = mutableListOf<String>()

    override suspend fun outline(itemId: String) = outlines[itemId] ?: ItemOutline(canBuild = true, canPaste = true)

    override suspend fun build(itemId: String): ItemOutline {
        val built = outline(itemId).copy(chapters = listOf(MapChapter("g1", "First part", charStart = 0)), canBuild = false)
        outlines[itemId] = built
        return built
    }

    override suspend fun paste(itemId: String, response: String): ItemOutline {
        if (!response.contains("listening-map.v1")) throw MapRejected("manual_map_schemaVersion_must_be_listening-map.v1")
        pasted += response
        return build(itemId)
    }

    override suspend fun prompt(itemId: String) = "Create a Listening Map for the item content below."
    override suspend fun repairPrompt(itemId: String, response: String, error: String) = "Repair the Listening Map JSON below. $error"
    var sleep = SleepPreview()
    val sleepQueries = mutableListOf<SleepQuery>()

    override suspend fun sleepPreview(query: SleepQuery): SleepPreview {
        sleepQueries += query
        return sleep
    }

    override suspend fun skim(itemId: String, backward: Boolean, positionMs: Long?, charStart: Int?) = skimPlan
}
