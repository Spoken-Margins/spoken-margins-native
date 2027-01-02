import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// Where a friend's Margin on an article lands when the friend's copy holds the same sentences but is not the
/// sender's edition: a line added above, a pull quote repeated at the top, other typography, emoji before the place.
///
/// `PortableArticleAnchorResolverTests` gives the resolver hand-built anchors. Here every anchor is made the way a
/// listener makes it, through the whole sending side: the real `SessionEngine` saves a written Margin at a word the
/// voice is reading, `SharedMarginExport.anchor` exports it, it is bounded as `SpokenMarginsPackageBuilder` bounds
/// it, and `PortableArticleAnchorResolver` places it. That is done for every word of the article.
///
/// The rule is the product's "never silently wrong" (docs/design/sharing-with-a-friend.md): a Margin is placed inside
/// the sentence it was made on, or it is not placed. Each test also holds a floor on how many taps are placed (nine in
/// ten; today all are), so it cannot pass by placing nothing, while a resolver that grows more careful still passes.
final class ArticleMarginPlacementAcrossEditionsTests: XCTestCase {
    /// A short news story. Sentences end in the same everyday words ("with it.", "at all."), and one line is a refrain.
    private static let story: [String] = [
        "The council met on Tuesday to settle the harbour budget.",
        "Nobody in the chamber expected the vote to go the way it did.",
        "After three hours the mayor said the town would simply have to live with it.",
        "The fishermen walked out before the count was read.",
        "Repairs to the old stone pier will now wait another year.",
        "The harbour master said he had no idea how his crews would cope with it.",
        "A second meeting is planned for the spring.",
        "That was the deal.",
        "Shopkeepers on the quay say the summer trade never came back at all.",
        "The ferry company has asked for its subsidy again.",
        "One councillor called the whole plan a polite way of doing nothing at all.",
        "That was the deal.",
        "The lighthouse keeper logs every passing ship by hand.",
        "Gulls circle the fish market at dawn and again at dusk.",
        "Tourists arrive each July for the regatta and leave within a week.",
        "The regional office has not answered the town's letters.",
        "Its last reply, in March, ran to two lines.",
        "The mayor read both lines aloud and then read them again.",
        "Nobody laughed.",
        "The budget passed by a single vote.",
    ]

    /// Four sentences to a paragraph.
    private static func article(_ sentences: [String]) -> String {
        stride(from: 0, to: sentences.count, by: 4).map { start in
            sentences[start..<min(start + 4, sentences.count)].joined(separator: " ")
        }.joined(separator: "\n\n")
    }

    /// The character range of each sentence in `article(sentences)`.
    private static func ranges(_ sentences: [String]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var offset = 0
        for (index, sentence) in sentences.enumerated() {
            if index > 0 { offset += index % 4 == 0 ? 2 : 1 }
            result.append(offset..<(offset + sentence.count))
            offset += sentence.count
        }
        return result
    }

    private struct Tap {
        let sentence: Int
        let offset: Int
    }

    /// The start of every word: each place a tap can land while the voice reads.
    private static func everyWord(_ sentences: [String]) -> [Tap] {
        var result: [Tap] = []
        for (index, range) in ranges(sentences).enumerated() {
            let characters = Array(sentences[index])
            for position in characters.indices where position == 0 || characters[position - 1] == " " {
                result.append(Tap(sentence: index, offset: range.lowerBound + position))
            }
        }
        return result
    }

    private struct Made {
        let tap: Tap
        let anchor: PortableAnchorEvidence
    }

    /// One written Margin at each tap, through the engine, and the anchor a packet would carry for it.
    private func senderAnchors(text: String, at taps: [Tap]) throws -> [Made] {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("article-placement-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let item = Item(id: "article", title: "Harbour budget", mediaType: "text", text: text,
                        externalReference: "https://example.com/harbour-budget", status: "ready")
        try store.saveItem(item)
        let audio = ReadingPointAudioClient()
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone", displayName: "Phone", capabilities: [
                "sync": ["canonical_persistence"], "playback": ["realtime_tts"],
                "interjection": ["record_audio", "capture_text_anchor"],
            ]),
            repository: store, audio: audio)
        let sessionId = try XCTUnwrap(try engine.startSession(itemId: item.id).sessionId)
        for (index, tap) in taps.enumerated() {
            audio.currentOffset = tap.offset
            _ = try engine.syncPlaybackProgress()
            let capture = try engine.beginWrittenInterjection()
            _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "Thought \(index).")
        }
        let stored = try store.loadItem(id: item.id)
        let margins = try store.loadInterjections(sessionId: sessionId).filter { $0.status == "active" }
        XCTAssertEqual(margins.count, taps.count)
        return try taps.map { tap in
            let margin = try XCTUnwrap(margins.first { $0.anchor.startChar == tap.offset }, "no Margin was made at \(tap.offset)")
            let anchor = SharedMarginExport.anchor(
                for: margin, item: stored, isNativeAudio: false, mediaChapters: [], machineEvidenceAssetIds: []
            ).bounded(
                prefix: margin.anchor.anchorBefore, suffix: margin.anchor.anchorAfter,
                commentLength: ExcerptCapRule.commentLength(transcript: margin.displayText ?? ""))
            return Made(tap: tap, anchor: anchor)
        }
    }

    private struct Tally {
        var onItsSentence = 0
        var notPlaced = 0
        var elsewhere: [String] = []
    }

    /// Places every anchor in the friend's text. `friendRange` gives, for a tap, where its sentence is in that text.
    private func place(_ made: [Made], senderText: String, friendText: String, friendRange: (Tap) -> Range<Int>) -> Tally {
        var tally = Tally()
        let edition = PortableArticleAnchorResolver.exactEditionSHA256(senderText)
        for margin in made {
            let resolution = PortableArticleAnchorResolver.resolve(
                anchor: margin.anchor, in: friendText, expectedExactEditionSHA256: edition)
            guard SharedMarginPlacementStatus.isPlaced(resolution), let start = resolution.localStartChar else {
                tally.notPlaced += 1
                continue
            }
            if friendRange(margin.tap).contains(start) {
                tally.onItsSentence += 1
            } else {
                tally.elsewhere.append(
                    "tap at \(margin.tap.offset) in sentence \(margin.tap.sentence), quote \"\(margin.anchor.exactText ?? "")\", placed at \(start)")
            }
        }
        return tally
    }

    // MARK: A line added above

    /// The publisher adds a line at the top, so every offset moves and the edition no longer matches.
    func testWithALineAddedAboveNoMarginLandsOnAnotherSentence() throws {
        let senderText = Self.article(Self.story)
        let made = try senderAnchors(text: senderText, at: Self.everyWord(Self.story))
        let added = "Updated 9 May with the final count.\n\n"
        let ranges = Self.ranges(Self.story)
        let tally = place(made, senderText: senderText, friendText: added + senderText) { tap in
            (ranges[tap.sentence].lowerBound + added.count)..<(ranges[tap.sentence].upperBound + added.count)
        }
        XCTAssertEqual(tally.elsewhere, [], "placed on a sentence the Margin was not made on")
        XCTAssertGreaterThanOrEqual(tally.onItsSentence, made.count * 9 / 10, "of \(made.count) taps; \(tally.notPlaced) not placed")
    }

    // MARK: A pull quote

    /// The friend's copy repeats one body sentence as a pull quote far above it. A Margin made in the body sentence
    /// lands on the body sentence or is not placed; it never moves up to the pull quote.
    func testAPullQuoteInTheFriendsCopyNeverTakesTheMargin() throws {
        let senderText = Self.article(Self.story)
        let body = 10 // "One councillor called the whole plan a polite way of doing nothing at all."
        let made = try senderAnchors(text: senderText, at: Self.everyWord(Self.story).filter { $0.sentence == body })
        let pullQuote = Self.story[body] + "\n\n"
        let range = Self.ranges(Self.story)[body]
        let tally = place(made, senderText: senderText, friendText: pullQuote + senderText) { _ in
            (range.lowerBound + pullQuote.count)..<(range.upperBound + pullQuote.count)
        }
        XCTAssertEqual(tally.elsewhere, [], "placed on the pull quote, or on another sentence")
        XCTAssertGreaterThanOrEqual(tally.onItsSentence, made.count * 9 / 10, "of \(made.count) taps; \(tally.notPlaced) not placed")
    }

    // MARK: Typography

    /// The sender's copy is typed plainly. The friend's has what another extractor or the publisher's system gives:
    /// curly quotes, a no-break space, a decomposed accent, an "fi" ligature, a soft hyphen. Same sentences.
    func testWithOtherTypographyNoMarginLandsOnAnotherSentence() throws {
        let sender = [
            "The cafe's owner said \"we'll manage\" and went back to the first table.",
            "Nobody at the first table had ordered anything at all.",
            "The Zoë was the café's only regular, and she had not come in at all.",
            "By five the owner had locked up and gone home for the night.",
            "It was the cooperative's first closure since the harbour fire.",
            "The owner said \"we'll manage\" once more and meant it.",
        ]
        let friend = [
            "The cafe\u{2019}s owner said \u{201C}we\u{2019}ll manage\u{201D} and went back to the \u{FB01}rst table.",
            "Nobody at the \u{FB01}rst table had ordered anything at\u{00A0}all.",
            "The Zoe\u{0308} was the cafe\u{0301}\u{2019}s only regular, and she had not come in at\u{00A0}all.",
            "By five the owner had locked up and gone home for the night.",
            "It was the co\u{00AD}operative\u{2019}s \u{FB01}rst closure since the harbour \u{FB01}re.",
            "The owner said \u{201C}we\u{2019}ll manage\u{201D} once more and meant it.",
        ]
        let senderText = Self.article(sender)
        let made = try senderAnchors(text: senderText, at: Self.everyWord(sender))
        let friendRanges = Self.ranges(friend)
        let tally = place(made, senderText: senderText, friendText: Self.article(friend)) { friendRanges[$0.sentence] }
        XCTAssertEqual(tally.elsewhere, [], "placed on a sentence the Margin was not made on")
        XCTAssertGreaterThanOrEqual(tally.onItsSentence, made.count * 9 / 10, "of \(made.count) taps; \(tally.notPlaced) not placed")
    }

    // MARK: Emoji and combining characters

    /// Offsets count Swift Characters on both phones. A family emoji, a flag and a decomposed accent before the place
    /// must not shift a Margin, on the same edition or on one with a line added above.
    func testEmojiAndCombiningCharactersBeforeThePlaceDoNotShiftIt() throws {
        let sender = ["\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466} Families \u{1F1EC}\u{1F1E7} filled the cafe\u{0301} by noon."]
            + Array(Self.story.prefix(8))
        let senderText = Self.article(sender)
        let made = try senderAnchors(text: senderText, at: Self.everyWord(sender))
        let ranges = Self.ranges(sender)

        let same = place(made, senderText: senderText, friendText: senderText) { ranges[$0.sentence] }
        XCTAssertEqual(same.elsewhere, [], "the same edition")
        XCTAssertEqual(same.onItsSentence, made.count, "on the same edition every Margin is placed; \(same.notPlaced) were not")

        let added = "Updated.\n\n"
        let shifted = place(made, senderText: senderText, friendText: added + senderText) { tap in
            (ranges[tap.sentence].lowerBound + added.count)..<(ranges[tap.sentence].upperBound + added.count)
        }
        XCTAssertEqual(shifted.elsewhere, [], "a line added above")
        XCTAssertGreaterThanOrEqual(shifted.onItsSentence, made.count * 9 / 10, "of \(made.count) taps; \(shifted.notPlaced) not placed")
    }
}

/// A player that is reading at the character the test says.
private final class ReadingPointAudioClient: AudioPlaybackClient {
    var currentOffset: Int?
    func prepareSpeechText(_ text: String) throws -> String { SpeechTextNormalizer.normalize(text) }
    func play(targetId: String) throws {}
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {}
    func pause() throws {}
    func stop() throws {}
    func currentCharOffset() -> Int? { currentOffset }
    func currentRecoveryCharOffset() -> Int? { currentOffset }
    func currentMediaTimeMs() -> Int? { nil }
    func currentPlaybackDurationMs() -> Int? { nil }
    func currentPlaybackPosition() -> PlaybackPosition? { nil }
    func isPlaybackComplete(targetId: String) -> Bool { false }
    func playbackStartStatus(targetId: String) -> PlaybackStartStatus { .confirmed }
    func isAwaitingRenderedAudio(targetId: String) -> Bool { false }
    func playbackTransportState(targetId: String) -> PlaybackTransportState? { nil }
    func setRemoteCommandHandlingEnabled(_ enabled: Bool) {}
}
