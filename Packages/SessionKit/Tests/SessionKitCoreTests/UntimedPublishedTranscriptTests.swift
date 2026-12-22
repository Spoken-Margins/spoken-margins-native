import Foundation
import SessionKit
import SessionKitPersistence
import XCTest

/// A published transcript with no times (80,000 Hours' Transistor `transcript.txt`) is saved as one segment over the
/// whole episode. These tests pin how it is told apart from a transcript with times, so the episode's words can be lined
/// up with its audio instead of staying one block nothing can follow (#5712).
final class UntimedPublishedTranscriptTests: XCTestCase {
    private func parse(_ body: String, type: String, url: String = "https://share.transistor.fm/s/bdf9f289/transcript") throws -> TranscriptTimeline? {
        try SourceTranscriptParsing.transcriptTimeline(
            from: Data(body.utf8), link: SourceTranscriptLink(url: url, type: type), itemId: "episode-1", durationMs: 6_945_000
        )
    }

    func testPlainAndHTMLTranscriptsAreUntimedAndCueFilesAreNot() throws {
        let words = "Rob Wiblin: Today I'm speaking with Nick Beckstead.\n\nNick Beckstead: Thanks for having me."
        let rows: [(String, String, String, Bool)] = [
            ("text/plain", ".txt", words, true),
            ("text/plain; charset=utf-8", ".txt", words, true),
            ("TEXT/PLAIN", "", words, true),
            ("text/html", ".html", "<p>\(words)</p>", true),
            ("text/vtt", ".vtt", "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nToday I'm speaking with Nick Beckstead.\n\n00:00:04.000 --> 00:00:06.000\nThanks for having me.", false),
            ("application/srt", ".srt", "1\n00:00:01,000 --> 00:00:04,000\nToday I'm speaking.\n\n2\n00:00:04,000 --> 00:00:06,000\nThanks.", false),
            ("application/json", ".json", #"{"segments":[{"startTime":1,"endTime":4,"body":"Today."},{"startTime":4,"endTime":6,"body":"Thanks."}]}"#, false),
            // A JSON transcript with no times is one block too, but under its own id; it is left as it was.
            ("application/json", ".json", #"{"text":"Only text"}"#, false),
        ]
        for (type, suffix, body, untimed) in rows {
            let timeline = try XCTUnwrap(parse(body, type: type, url: "https://share.transistor.fm/s/bdf9f289/transcript\(suffix)"), type)
            XCTAssertEqual(SourceTranscriptParsing.untimedPublishedText(timeline) != nil, untimed, type)
        }
        let plain = try XCTUnwrap(parse(words, type: "text/plain"))
        XCTAssertEqual(SourceTranscriptParsing.untimedPublishedText(plain), "Rob Wiblin: Today I'm speaking with Nick Beckstead. Nick Beckstead: Thanks for having me.")
    }

    func testOnlyOneSegmentUnderTheUntimedIdCounts() {
        func timeline(_ segments: [(String, String)]) -> TranscriptTimeline {
            TranscriptTimeline(
                segments: segments.enumerated().map { index, entry in
                    MediaTimelineSegment(id: entry.0, startMs: index * 1_000, endMs: index * 1_000 + 1_000, text: entry.1)
                },
                chapters: [], durationMs: 10_000)
        }
        XCTAssertEqual(SourceTranscriptParsing.untimedPublishedText(timeline([("transcript-a-plain-0001", " Words. ")])), "Words.")
        XCTAssertNil(SourceTranscriptParsing.untimedPublishedText(timeline([("transcript-a-plain-0001", "  \n ")])), "empty text")
        XCTAssertNil(SourceTranscriptParsing.untimedPublishedText(timeline([])), "no segments")
        XCTAssertNil(SourceTranscriptParsing.untimedPublishedText(timeline([("seg-0001", "Words.")])), "a recognised segment")
        XCTAssertNil(SourceTranscriptParsing.untimedPublishedText(timeline([("transcript-a-plain-0001-x", "Words.")])), "a lookalike id")
        XCTAssertNil(
            SourceTranscriptParsing.untimedPublishedText(timeline([("transcript-a-plain-0001", "One."), ("seg-0002", "Two.")])),
            "two segments have times between them")
    }

    func testStoreAnswersFromTheNewestTimelineOnly() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("untimed-\(UUID().uuidString).sqlite").path
        let store = try SQLiteSessionStore(path: path)
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertNil(try store.untimedPublishedTranscriptText(itemId: "episode-1"), "no timeline")

        let published = try XCTUnwrap(parse("Today I'm speaking with Nick Beckstead.\nThanks for having me.", type: "text/plain"))
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(id: "transcript-episode-1", itemId: "episode-1", createdAt: Date(), timeline: published))
        XCTAssertEqual(try store.untimedPublishedTranscriptText(itemId: "episode-1"), "Today I'm speaking with Nick Beckstead. Thanks for having me.")
        XCTAssertNil(try store.untimedPublishedTranscriptText(itemId: "episode-2"), "another item")

        // Lined up: the same record now holds the sentences with their times, so the item is left alone after that.
        let lined = TranscriptTimeline(
            segments: [
                MediaTimelineSegment(id: "spot-0001", startMs: 1_000, endMs: 3_000, text: "Today I'm speaking with Nick Beckstead."),
                MediaTimelineSegment(id: "spot-0002", startMs: 3_000, endMs: 4_500, text: "Thanks for having me."),
            ],
            chapters: [], durationMs: 6_945_000)
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(id: "transcript-episode-1", itemId: "episode-1", createdAt: Date(), timeline: lined))
        XCTAssertNil(try store.untimedPublishedTranscriptText(itemId: "episode-1"))
    }
}
