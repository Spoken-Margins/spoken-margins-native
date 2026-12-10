import Foundation
import XCTest
@testable import SessionKit

/// #6071: Next sentence passed over the sentence after an image caption. On the Wikipedia article "Lost and found",
/// imported from Safari, Next from the caption at 398 went to 644, past the next caption (459) and the sentence after
/// it (518). A caption has no closing full stop, so the sentence skip, which stopped only after `.`, `?` or `!`, ran on
/// to the end of the next real sentence. Paragraph mode stopped at both, so Next sentence went further than Next
/// paragraph. A paragraph break now ends a sentence for Back and Forward, as it does in the Now passage; a single line break
/// still does not, and a Margin's anchor is measured as before.
final class SentenceSkipLineBreakTests: XCTestCase {
    private let profile = RuntimeCapabilityProfile(
        id: "phone-tablet-online",
        displayName: "Phone/Tablet Online",
        capabilities: [
            "sync": ["canonical_persistence"],
            "playback": ["realtime_tts"],
            "timeline": ["chapter_timing"]
        ]
    )

    /// The start of the article's text as the Safari import saved it (blocks joined by a blank line, no title), so the
    /// offsets are the ones in the issue: 398, 459, 518 and 644.
    static let lostAndFound = [
        "A lost and found (American English) or lost property (British English), or lost articles (also Canadian English) "
            + "is an office in a public building or area where people can go to retrieve lost articles that may have been "
            + "found by others. Frequently found at museums, amusement parks and schools, a lost and found will typically be "
            + "a clearly marked box or room in a location near the main entrance.",
        "Items stored in a lost property office in West Berlin, 1973",
        "Entrance to the Transport for London lost property office",
        "Some lost and found offices will try to contact the owners of any lost items if there are any personal "
            + "identifiers available. Practically all will either sell, give away, or discard items after a certain period "
            + "has passed to clear their storage.",
        "Various cultures have lost-and-found social and legal systems dating back centuries."
    ].joined(separator: "\n\n")

    private final class TextAudio: AudioPlaybackClient {
        var charOffset: Int?
        func prepareSpeechText(_ text: String) throws -> String { text }
        func play(targetId: String) throws { try play(targetId: targetId, from: 0) }
        func play(targetId: String, from charOffset: Int) throws { self.charOffset = charOffset }
        func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {}
        func currentPlaybackPosition() -> PlaybackPosition? {
            charOffset.map { PlaybackPosition(textStart: $0, textEnd: $0 + 1, anchorConfidence: .textRange) }
        }
        func currentCharOffset() -> Int? { charOffset }
        func currentMediaTimeMs() -> Int? { nil }
        func pause() throws {}
        func stop() throws {}
    }

    private func playing(_ text: String, at offset: Int) throws -> (SessionEngine, TextAudio, InMemorySessionRepository) {
        let item = Item(id: "item-a", title: "A", mediaType: "text", text: text, externalReference: nil, status: "ready")
        let audio = TextAudio()
        let repository = InMemorySessionRepository(items: [item.id: item])
        let engine = SessionEngine(profile: profile, repository: repository, audio: audio)
        _ = try engine.startSession(itemId: item.id)
        audio.charOffset = offset
        return (engine, audio, repository)
    }

    private func offset(_ engine: SessionEngine, _ repository: InMemorySessionRepository) throws -> Int {
        try XCTUnwrap(repository.loadSession(id: try XCTUnwrap(engine.snapshot.sessionId))).position.charOffset
    }

    /// Forward stops from `start`, as many as `count`.
    private func forwardStops(_ text: String, from start: Int, unit: String = "sentence", count: Int) throws -> [Int] {
        let (engine, _, repository) = try playing(text, at: start)
        var stops: [Int] = []
        for _ in 0..<count {
            try engine.skipForward(unit: unit)
            stops.append(try offset(engine, repository))
        }
        return stops
    }

    func testTheIssueOffsetsAreTheArticleText() {
        let text = Self.lostAndFound
        for (needle, at) in [("Items stored", 398), ("Entrance to", 459), ("Some lost", 518), ("Practically", 644)] {
            XCTAssertEqual(text.distance(from: text.startIndex, to: text.range(of: needle)!.lowerBound), at, needle)
        }
    }

    func testNextSentenceStopsAtEachCaptionAndTheSentenceAfter() throws {
        XCTAssertEqual(try forwardStops(Self.lostAndFound, from: 398, count: 3), [459, 518, 644])
    }

    func testPreviousSentenceGoesBackOneStopAtATime() throws {
        let (engine, audio, repository) = try playing(Self.lostAndFound, at: 644)
        try engine.skipBack(unit: "sentence")
        XCTAssertEqual(try offset(engine, repository), 518)
        try engine.skipBack(unit: "sentence")
        XCTAssertEqual(try offset(engine, repository), 459)
        try engine.skipBack(unit: "sentence")
        XCTAssertEqual(try offset(engine, repository), 398)
        XCTAssertEqual(audio.charOffset, 398, "the speech goes on from the caption")
    }

    func testParagraphStopsAreUnchanged() throws {
        let text = Self.lostAndFound
        let various = text.distance(from: text.startIndex, to: text.range(of: "Various")!.lowerBound)
        XCTAssertEqual(try forwardStops(text, from: 398, unit: "paragraph", count: 3), [459, 518, various])
    }

    /// The neighbours of a caption: each line ends a sentence however it ends, and an ordinary stop still does.
    func testEveryLineIsAStopHoweverItEnds() throws {
        let rows: [(name: String, lines: [String])] = [
            ("caption ending in a year", ["Shown here in 1973", "Next sentence. Another one."]),
            ("caption ending in a closing quote", ["The sign read \u{201C}Lost property\u{201D}", "Next sentence. Another one."]),
            ("caption ending in a straight quote", ["The sign read \"Lost property\"", "Next sentence. Another one."]),
            ("heading without punctuation", ["History", "Next sentence. Another one."]),
            ("caption ending in a bracket", ["A box of umbrellas (2019)", "Next sentence. Another one."])
        ]
        for row in rows {
            let text = (["Opening sentence."] + row.lines).joined(separator: "\n\n")
            let caption = "Opening sentence.\n\n".count
            let next = caption + row.lines[0].count + 2
            let another = next + "Next sentence. ".count
            XCTAssertEqual(try forwardStops(text, from: 0, count: 3), [caption, next, another], row.name)
        }
    }

    /// An empty caption (two blank lines in a row) and a Windows line break are one stop, never a stop on nothing.
    func testBlankRunsAndWindowsBreaksAreOneStop() throws {
        let empty = "Opening sentence.\n\n\n\nCaption here\n\nLast sentence."
        let emptyCaption = "Opening sentence.\n\n\n\n".count
        XCTAssertEqual(try forwardStops(empty, from: 0, count: 2), [emptyCaption, emptyCaption + "Caption here\n\n".count])
        let windows = "Opening sentence.\r\n\r\nCaption here\r\n\r\nLast sentence."
        let caption = "Opening sentence.\r\n\r\n".count
        XCTAssertEqual(try forwardStops(windows, from: 0, count: 2), [caption, caption + "Caption here\r\n\r\n".count])
    }

    /// A single line break is space, as the Now passage reads it: a hard-wrapped line (a PDF's) is not a sentence, so
    /// Next sentence still goes to the next full stop there.
    func testAHardWrappedLineIsNotAStop() throws {
        let text = "Opening sentence. A long sentence that wraps\nonto a second line and ends here. Last one."
        let wrappedEnd = "Opening sentence. A long sentence that wraps\nonto a second line and ends here. ".count
        XCTAssertEqual(try forwardStops(text, from: 0, count: 2), ["Opening sentence. ".count, wrappedEnd])
        let (engine, _, repository) = try playing(text, at: wrappedEnd)
        try engine.skipBack(unit: "sentence")
        XCTAssertEqual(try offset(engine, repository), "Opening sentence. ".count)
    }

    /// A caption as the last line ends the item on the next Forward, and Back reaches it.
    func testACaptionAsTheLastLine() throws {
        let text = "Opening sentence.\n\nA closing picture"
        let caption = "Opening sentence.\n\n".count
        let (engine, _, repository) = try playing(text, at: 0)
        try engine.skipForward(unit: "sentence")
        XCTAssertEqual(try offset(engine, repository), caption)
        try engine.skipForward(unit: "sentence")
        XCTAssertEqual(engine.snapshot.phase, .finished)
    }

    /// Must not break: a Margin made on the caption keeps the range it always had, up to the next full stop, so the
    /// anchors a new build records match the ones an older build records and reads.
    func testAMarginAnchorOnACaptionIsMeasuredAsBefore() throws {
        let (engine, _, _) = try playing(Self.lostAndFound, at: 398)
        let anchor = engine.textAnchor(in: Self.lostAndFound, startingAt: 398)
        XCTAssertEqual(anchor.startChar, 398)
        XCTAssertEqual(anchor.endChar, 644)
    }
}
