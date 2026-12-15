import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitTestInputs
import XCTest

/// #6304: Cole followed The Cognitive Revolution and its episode played with no chapters and no transcript, though
/// the feed's show notes list 13 chapters and the episode page carries a timed transcript. The fixtures are the real
/// feed item and the real page, fetched 2026-12-15 (the page has only its scripts, styles and drawings taken out).
final class EpisodePageExtrasTests: XCTestCase {
    private static let feedItem = TestInputs.packageURL("Tests/SessionKitCoreTests/Fixtures/cognitive-revolution-2026-12-15-feed-item.xml")
    private static let page = TestInputs.packageURL("Tests/SessionKitCoreTests/Fixtures/cognitive-revolution-2026-12-15-episode-page.html")

    private static let chapterStarts = [
        0, 166_000, 823_000, 1_130_000, 1_228_000, 1_285_000, 1_977_000,
        2_267_000, 2_864_000, 3_417_000, 3_882_000, 4_443_000, 4_548_000,
    ]

    private func realItem() throws -> ParsedFeedItem {
        let items = try FeedParser().parse(data: Data(contentsOf: Self.feedItem)).items
        XCTAssertEqual(items.count, 1)
        return try XCTUnwrap(items.first)
    }

    // MARK: Show-notes chapters from a followed feed

    /// The bug: Following stored the notes on one line and read chapters from that line, where
    /// "(00:00) About the Episode (02:46) Legacy ERP systems" can't be told from prose.
    func testTheOneLineSummaryLosesTheChapterList() throws {
        let summary = try XCTUnwrap(realItem().summary)
        XCTAssertFalse(summary.contains("\n"))
        XCTAssertNil(TimestampedDescriptionChapterParser.parse(summary))
    }

    func testTheFeedItemKeepsEveryShowNotesChapter() throws {
        let chapters = try XCTUnwrap(realItem().descriptionChapters)
        XCTAssertEqual(chapters.source, .timestampedDescription)
        XCTAssertEqual(chapters.chapters.map(\.startMs), Self.chapterStarts)
        XCTAssertEqual(chapters.chapters.first?.title, "About the Episode")
        XCTAssertEqual(chapters.chapters[2].title, "Automating finance workflows (Part 1)")
        XCTAssertEqual(chapters.chapters.last?.title, "Outro")
    }

    /// The richest notes win: a short description must not replace the full notes' list, in either order.
    func testTheLongestChapterListWinsWhicheverElementComesFirst() throws {
        let short = "<description>(00:00) Intro (05:00) – End</description>"
        let full = "<content:encoded><![CDATA[<p>(00:00) Intro</p><p>(02:00) Middle</p><p>(05:00) End</p>]]></content:encoded>"
        for body in [short + full, full + short] {
            let xml = """
            <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><title>S</title>
            <item><title>E</title><link>https://example.com/e</link>\(body)</item></channel></rss>
            """
            let item = try XCTUnwrap(FeedParser().parse(data: Data(xml.utf8)).items.first)
            XCTAssertEqual(item.descriptionChapters?.chapters.map(\.startMs), [0, 120_000, 300_000], body)
        }
    }

    func testAFeedEntryCarriesTheChaptersAndOlderEntriesStillDecode() throws {
        var entry = FeedEntry(id: "e", subscriptionId: "s", canonicalURL: "https://example.com/e", title: "E")
        entry.descriptionChapters = PublisherChapterCollection(source: .timestampedDescription, chapters: [
            PublisherChapter(title: "A", startMs: 0), PublisherChapter(title: "B", startMs: 60_000),
        ])
        let data = try JSONEncoder().encode(entry)
        XCTAssertEqual(try JSONDecoder().decode(FeedEntry.self, from: data).descriptionChapters, entry.descriptionChapters)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "descriptionChapters")
        let decoded = try JSONDecoder().decode(FeedEntry.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(decoded.descriptionChapters)
    }

    // MARK: The episode page

    func testTheRealPageGivesItsTimedTranscriptAndItsChapters() throws {
        let html = try String(contentsOf: Self.page, encoding: .utf8)
        let extras = EpisodePageReader.read(html: html, itemId: "item", durationMs: 4_700_000)
        let transcript = try XCTUnwrap(extras.transcript)
        let segments = transcript.segments
        XCTAssertEqual(segments.count, 81, "one passage per distinct time on the page (104 paragraphs under 81 times)")
        XCTAssertEqual(segments.first?.startMs, 0)
        XCTAssertTrue(segments[0].text.hasPrefix("Hello, and welcome back to the Cognitive Revolution!"), segments[0].text)
        XCTAssertEqual(segments[1].startMs, 166_000)
        XCTAssertTrue(segments[1].text.hasPrefix("Deepgram: Deepgram provides"), segments[1].text)
        XCTAssertEqual(segments[2].startMs, 278_000)
        XCTAssertTrue(segments[2].text.hasPrefix("Nathan Labenz: Stephen Hedlund, head of finance"), segments[2].text)
        XCTAssertFalse(segments.contains { $0.text.contains("Main Episode") }, "a section heading is not speech")
        for (lhs, rhs) in zip(segments, segments.dropFirst()) {
            XCTAssertLessThan(lhs.startMs, rhs.startMs, "paragraphs under one time are one passage")
            XCTAssertEqual(lhs.endMs, rhs.startMs)
        }
        XCTAssertEqual(segments.map(\.id).count, Set(segments.map(\.id)).count)
        // The words alone go to the aligner: no show notes, no pulled quotes, no links list.
        let text = try XCTUnwrap(extras.transcriptText)
        XCTAssertTrue(text.hasPrefix("Hello, and welcome back"))
        XCTAssertFalse(text.contains("Quotes worth pulling"))
        XCTAssertFalse(text.contains("CHAPTERS"))
        XCTAssertEqual(text.components(separatedBy: "\n\n").count, 81)
        // The chapter list beside it, and none of the transcript's own times.
        XCTAssertEqual(extras.chapters?.chapters.map(\.startMs), Self.chapterStarts)
        XCTAssertEqual(extras.chapters?.chapters[1].title, "Legacy ERP systems")
        XCTAssertEqual(extras.chapters?.chapters.last?.title, "Outro")
    }

    /// Neighbouring page shapes. Each row: the page, then whether it reads a transcript (its first starts) and chapters.
    func testNeighbouringPageShapes() {
        let speech = "and then we talked about the thing that matters most to listeners who care about the show, which is whether the people on it say something true, and whether they say it well enough to remember"
        func paragraphs(_ stamps: [String], _ format: (String, Int) -> String) -> String {
            stamps.enumerated().map { format($0.element, $0.offset) }.joined()
        }
        let tenStamps = (0..<10).map { String(format: "%02d:%02d", $0 * 3, 7) }
        let rows: [(String, String, [Int]?, [Int]?)] = [
            ("bracketed, speaker after", paragraphs(tenStamps) { "<p>[\($0)] Host: \(speech) \($1)</p>" }, [7_000, 187_000], nil),
            ("parenthesised", paragraphs(tenStamps) { "<p>(\($0)) \(speech) \($1)</p>" }, [7_000, 187_000], nil),
            ("bare with a dash", paragraphs(tenStamps) { "<p>\($0) - \(speech) \($1)</p>" }, [7_000, 187_000], nil),
            ("time on its own line", paragraphs(tenStamps) { "<p><b>Guest</b></p><p>\($0)</p><p>\(speech) \($1)</p>" }, [7_000, 187_000], nil),
            ("hh:mm:ss", paragraphs((0..<10).map { "01:0\($0):00" }) { "<p>[\($0)] \(speech) \($1)</p>" }, [3_600_000, 3_660_000], nil),
            ("touching brackets", paragraphs(tenStamps) { "<p><strong>[\($0)]</strong><strong>Guest:</strong> \(speech) \($1)</p>" }, [7_000, 187_000], nil),
            ("chapter list only", "<p>(00:00) Intro</p><p>(02:46) Legacy systems</p><p>(13:43) Workflows</p>", nil, [0, 166_000, 823_000]),
            ("too few paragraphs", paragraphs(Array(tenStamps.prefix(4))) { "<p>[\($0)] \(speech) \($1)</p>" }, nil, nil),
            ("short lines are a list, not speech", paragraphs(tenStamps) { "<p>[\($0)] Part \($1)</p>" }, nil, [7_000, 187_000, 367_000, 547_000, 727_000, 907_000, 1_087_000, 1_267_000, 1_447_000, 1_627_000]),
            ("prose with times", "<p>We recorded at 10:30 and again at 11:45, then (14:00) we stopped.</p>", nil, nil),
            ("clock times around the page", "<p>4:00 PM</p><p>Doors open</p><p>(00:00) Intro</p><p>(05:00) End</p><p>9:30 AM</p>", nil, nil),
            ("empty", "", nil, nil),
        ]
        for (name, html, transcriptStarts, chapterStarts) in rows {
            let extras = EpisodePageReader.read(html: html, itemId: "i", durationMs: nil)
            XCTAssertEqual(extras.transcript.map { Array($0.segments.prefix(2).map(\.startMs)) }, transcriptStarts, name)
            XCTAssertEqual(extras.chapters?.chapters.map(\.startMs), chapterStarts, name)
        }
    }

    /// Times that go back start a new list: a chapter list followed by a transcript is two lists, and the transcript
    /// keeps only its own run.
    func testAListThenATranscriptAreReadApart() throws {
        let speech = "and then we talked about the thing that matters most to listeners who care about the show, which is whether the people on it say something true, and whether they say it well enough to remember"
        let chapters = "<p>(00:00) Intro</p><p>(30:00) Middle</p><p>(59:00) End</p>"
        let transcript = (0..<12).map { "<p>[\(String(format: "%02d", $0)):00] \(speech)</p>" }.joined()
        let extras = EpisodePageReader.read(html: chapters + transcript, itemId: "i", durationMs: 3_600_000)
        XCTAssertEqual(extras.transcript?.segments.count, 12)
        XCTAssertEqual(extras.transcript?.segments.last?.startMs, 660_000)
        XCTAssertEqual(extras.chapters?.chapters.map(\.startMs), [0, 1_800_000, 3_540_000])
    }

    /// A long paragraph after the chapter list (a sponsor read, a footer) neither joins the last chapter nor turns
    /// the list into "speech", and it is not glued onto the transcript's last paragraph either.
    func testProseAfterAListOrATranscriptStaysOut() throws {
        let speech = "and then we talked about the thing that matters most to listeners who care about the show, which is whether the people on it say something true, and whether they say it well enough to remember"
        let footer = "<p><strong>Sponsor</strong></p><p>" + String(repeating: "This episode is brought to you by a company that sells things. ", count: 20) + "</p>"
        let chapters = (0..<13).map { "<p>(\(String(format: "%02d", $0 * 5)):00) Chapter \($0)</p>" }.joined()
        let transcript = (0..<12).map { "<p>[\(String(format: "%02d", $0)):00] \(speech)</p>" }.joined()
        let extras = EpisodePageReader.read(html: chapters + footer + transcript + footer, itemId: "i", durationMs: nil)
        XCTAssertEqual(extras.chapters?.chapters.count, 13)
        XCTAssertEqual(extras.chapters?.chapters.last?.title, "Chapter 12")
        XCTAssertEqual(extras.transcript?.segments.count, 12)
        XCTAssertFalse(try XCTUnwrap(extras.transcriptText).contains("brought to you"))
    }

    /// One stamp a few seconds out of order keeps the transcript whole; a big step back starts a new list.
    func testOneStampOutOfOrderKeepsTheTranscriptWhole() {
        let speech = "and then we talked about the thing that matters most to listeners who care about the show, which is whether the people on it say something true, and whether they say it well enough to remember"
        var stamps = (0..<20).map { $0 * 60 }
        stamps[12] = stamps[11] - 5
        let html = stamps.map { "<p>[\(String(format: "%02d:%02d", $0 / 60, $0 % 60))] \(speech)</p>" }.joined()
        XCTAssertEqual(EpisodePageReader.read(html: html, itemId: "i", durationMs: nil).transcript?.segments.count, 20)
    }

    func testAPageOverTheLimitIsNotRead() {
        let big = String(repeating: "<p>[00:01] word word word word word word word word word word word word</p>", count: 80_000)
        XCTAssertGreaterThan(big.utf8.count, EpisodePageReader.maximumPageBytes)
        XCTAssertTrue(EpisodePageReader.read(html: big, itemId: "i", durationMs: nil).isEmpty)
    }
    // MARK: Which page is read

    private func episode(page: String?, audio: String? = "https://traffic.megaphone.fm/RINTP5193847232.mp3", transcriptId: String? = nil) -> LibraryItemSummary {
        var item = Item(id: "i", title: "E", mediaType: "podcast", text: nil, externalReference: page, status: "ready",
                        media: audio.map { ItemMedia(sourceType: .remoteStream, url: $0, durationMs: 4_671_000) },
                        transcriptId: transcriptId)
        item.fromPrivateFeed = nil
        return LibraryItemSummary(item)
    }

    func testThePageReadIsTheEpisodesOwnPublicPage() {
        let page = "https://www.cognitiverevolution.ai/the-zero-day-close-rillet-s-stephen-hedlund-on-agentic-erp-real-time-books-outcome-pricing/"
        XCTAssertEqual(EpisodePageReader.pageToRead(for: episode(page: page), hasChapters: false)?.absoluteString, page)
        // Still read for a transcript when chapters are there, and for chapters when a transcript is.
        XCTAssertNotNil(EpisodePageReader.pageToRead(for: episode(page: page), hasChapters: true))
        XCTAssertNotNil(EpisodePageReader.pageToRead(for: episode(page: page, transcriptId: "t"), hasChapters: false))
        // Nothing left to find.
        XCTAssertNil(EpisodePageReader.pageToRead(for: episode(page: page, transcriptId: "t"), hasChapters: true))
        // Not an episode, not a page, not public.
        XCTAssertNil(EpisodePageReader.pageToRead(for: episode(page: page, audio: nil), hasChapters: false))
        XCTAssertNil(EpisodePageReader.pageToRead(for: episode(page: nil), hasChapters: false))
        XCTAssertNil(EpisodePageReader.pageToRead(for: episode(page: "https://traffic.megaphone.fm/RINTP5193847232.mp3"), hasChapters: false))
        XCTAssertNil(EpisodePageReader.pageToRead(for: episode(page: "https://example.com/episode.m4a?x=1"), hasChapters: false))
        XCTAssertNil(EpisodePageReader.pageToRead(for: episode(page: "http://example.com/episode"), hasChapters: false))
        XCTAssertNil(EpisodePageReader.pageToRead(for: episode(page: "not a link"), hasChapters: false))
        var privateEpisode = episode(page: page)
        privateEpisode.fromPrivateFeed = true
        XCTAssertNil(EpisodePageReader.pageToRead(for: privateEpisode, hasChapters: false))
        var trashed = episode(page: page)
        trashed.deletedAt = Date()
        XCTAssertNil(EpisodePageReader.pageToRead(for: trashed, hasChapters: false))
    }
}
