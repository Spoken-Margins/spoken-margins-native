import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// A friend's article Margin whose quote is only the last words of a sentence is never placed on another sentence that
/// ends the same way (#7234). The real engine makes each Margin, over real SQLite, and the real export builds its anchor.
final class ShortQuotePlacementTests: XCTestCase {
    private let sentences = [
        "The council met on Tuesday to talk about the harbour.",
        "Nobody in the room expected the meeting to run long.",
        "After three hours the mayor said the town would simply have to live with it.",
        "The fishing fleet has been shrinking for a decade.",
        "Two of the oldest boats were sold to a yard up the coast.",
        "The harbour master said he had no idea how his crews would cope with it.",
        "A retired pilot asked whether the dredging could start again.",
        "The engineer replied that the money had been spent on the sea wall.",
        "Several people wanted to put the question to a vote.",
        "The chair ruled that there was nothing yet to put to the vote.",
        "Outside, the wind had picked up and the ferry was late again.",
        "A shop owner said the summer visitors would notice it first.",
        "Her neighbour disagreed and said they would never notice it at all.",
        "The school had already cancelled its trip to the island.",
        "Parents were told to expect the same thing next spring.",
        "The minutes record that the meeting ended without a decision.",
        "One councillor promised to raise the matter again.",
        "Another said she had heard that promise before and did not believe it again.",
        "By Friday the notice on the quay had been torn down.",
        "Somebody had written underneath it that the town deserved better than this.",
    ]

    /// The 20 sentences, four to a paragraph.
    private func article(_ sentences: [String]) -> String {
        stride(from: 0, to: sentences.count, by: 4)
            .map { sentences[$0..<min($0 + 4, sentences.count)].joined(separator: " ") }
            .joined(separator: "\n\n")
    }

    private func offsets(of sentences: [String], in text: String) -> [Range<Int>] {
        sentences.map { sentence in
            let range = text.range(of: sentence)!
            let start = text.distance(from: text.startIndex, to: range.lowerBound)
            return start..<(start + sentence.count)
        }
    }

    private struct Made { var sentence: Int; var anchor: PortableAnchorEvidence }

    /// A written Margin at each place, made by the engine and anchored as the packet builder anchors it.
    private func margins(in text: String, at places: [(sentence: Int, offset: Int)]) throws -> [Made] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("short-quote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteSessionStore(path: directory.appendingPathComponent("library.sqlite").path)
        let item = Item(id: "article", title: "Harbour", mediaType: "text", text: text,
                        externalReference: "https://example.com/harbour", status: "ready")
        try store.saveItem(item)
        let audio = SpokenOffsetAudio()
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone", displayName: "Phone", capabilities: [
                "sync": ["canonical_persistence"], "playback": ["realtime_tts"],
                "interjection": ["record_audio", "capture_text_anchor"]
            ]),
            repository: store, audio: audio)
        let sessionId = try XCTUnwrap(engine.startSession(itemId: item.id).sessionId)
        return try places.enumerated().map { index, place in
            audio.currentOffset = place.offset
            _ = try engine.syncPlaybackProgress()
            let capture = try engine.beginWrittenInterjection()
            _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "Thought \(index).")
            let saved = try XCTUnwrap(store.loadInterjections(sessionId: sessionId).first { $0.transcript == "Thought \(index)." }
                ?? store.loadInterjections(sessionId: sessionId).first { $0.displayText == "Thought \(index)." })
            let anchor = SharedMarginExport.anchor(
                for: saved, item: item, isNativeAudio: false, mediaChapters: [], machineEvidenceAssetIds: []
            ).bounded(prefix: saved.anchor.anchorBefore, suffix: saved.anchor.anchorAfter, commentLength: 10)
            _ = try? engine.resumePlayback()
            return Made(sentence: place.sentence, anchor: anchor)
        }
    }

    private func everyWord(of sentences: [String], in text: String) -> [(sentence: Int, offset: Int)] {
        let characters = Array(text)
        return offsets(of: sentences, in: text).enumerated().flatMap { index, range in
            range.filter { $0 == range.lowerBound || characters[$0 - 1] == " " }.map { (index, $0) }
        }
    }

    private func resolve(_ anchor: PortableAnchorEvidence, in copy: String, sender: String) -> ImportedAnchorResolution {
        PortableArticleAnchorResolver.resolve(
            anchor: anchor, in: copy,
            expectedExactEditionSHA256: PortableArticleAnchorResolver.exactEditionSHA256(sender))
    }

    func testAShortTailWhoseSentenceWasRewordedIsNotPlaced() throws {
        let sender = article(sentences)
        let tapped = offsets(of: sentences, in: sender)[2].upperBound - "with it.".count
        let made = try XCTUnwrap(margins(in: sender, at: [(2, tapped)]).first)
        XCTAssertEqual(made.anchor.exactText?.trimmingCharacters(in: .whitespaces), "with it.")
        var friend = sentences
        friend[2] = "After three hours the mayor said the town would accept the shortfall."
        let resolution = resolve(made.anchor, in: article(friend), sender: sender)
        XCTAssertFalse(SharedMarginPlacementStatus.isPlaced(resolution),
                       "the passage is gone from the friend's copy, but the Margin was placed")
    }

    /// Where a placed Margin landed: nil when not placed.
    private func sentence(of resolution: ImportedAnchorResolution, in copy: String, sentences: [String]) -> Int? {
        guard SharedMarginPlacementStatus.isPlaced(resolution), let start = resolution.localStartChar else { return nil }
        return offsets(of: sentences, in: copy).firstIndex { $0.contains(start) }
    }

    func testNoTapWhoseSentenceWasRewordedLandsOnAnotherSentence() throws {
        let sender = article(sentences)
        var placedElsewhere: [String] = []
        for made in try margins(in: sender, at: everyWord(of: sentences, in: sender)) {
            var friend = sentences
            friend[made.sentence] = "This passage was rewritten by an editor."
            let copy = article(friend)
            let resolution = resolve(made.anchor, in: copy, sender: sender)
            if let landed = sentence(of: resolution, in: copy, sentences: friend), landed != made.sentence {
                placedElsewhere.append("\(made.sentence)->\(landed) \(made.anchor.exactText ?? "")")
            }
        }
        XCTAssertEqual(placedElsewhere, [])
    }

    func testNoTapPastAFreeOpeningLandsInTheOpening() throws {
        let sender = article(sentences)
        let opening = Array(sentences.prefix(9))
        var placedElsewhere: [String] = []
        for made in try margins(in: sender, at: everyWord(of: sentences, in: sender)) where made.sentence >= 9 {
            let resolution = resolve(made.anchor, in: article(opening), sender: sender)
            if SharedMarginPlacementStatus.isPlaced(resolution) {
                placedElsewhere.append("\(made.sentence) \(made.anchor.exactText ?? "")")
            }
        }
        XCTAssertEqual(placedElsewhere, [])
    }

    /// The same sentences in another edition: every Margin stays placed on its own sentence.
    func testAnotherEditionWithTheSameSentencesKeepsEveryMarginOnItsSentence() throws {
        let sender = article(sentences)
        let made = try margins(in: sender, at: everyWord(of: sentences, in: sender))
        let typeset = sentences.map { $0.replacingOccurrences(of: "Outside, ", with: "Outside — ") }
        let copies: [(String, String, [String])] = [
            ("a header added", "Harbour news 🌊 by Zoë.\n\n" + sender, sentences),
            ("other paragraph breaks", sentences.joined(separator: " "), sentences),
            ("a pull quote at the end", sender + "\n\n“would simply have to live with it.”", sentences),
            ("typography", article(typeset), typeset),
        ]
        for (label, copy, copied) in copies {
            let wrong = made.filter { margin in
                sentence(of: resolve(margin.anchor, in: copy, sender: sender), in: copy, sentences: copied) != margin.sentence
            }
            XCTAssertEqual(wrong.map { "\($0.sentence) \($0.anchor.exactText ?? "")" }, [], label)
        }
    }

    func testNeighbouringInputs() {
        func placed(_ quote: String, prefix: String?, start: Int? = nil, in copy: String) -> Int? {
            PortableArticleAnchorResolver.resolve(
                anchor: PortableAnchorEvidence(anchorType: .text, startChar: start, exactText: quote, prefix: prefix),
                in: copy, expectedExactEditionSHA256: nil
            ).localStartChar
        }
        let cases: [(String, Int?, Int?)] = [
            ("one word, its words before", placed("vote.", prefix: "put to the ", in: "We put to the vote."), 14),
            ("one word, other words before", placed("vote.", prefix: "put to the ", in: "Nobody could vote."), nil),
            ("one word, no words before", placed("vote.", prefix: nil, in: "Nobody could vote."), nil),
            ("inside another word", placed("the", prefix: nil, in: "Another one."), nil),
            ("starts mid-word, same words", placed("ith it.", prefix: "have to live with ", in: "You have to live with it."), 18),
            ("starts mid-word, other words", placed("ith it.", prefix: "have to live with ", in: "They cope with it."), nil),
            ("emoji and accents before", placed("with it.", prefix: "Zoë 👍🏽 will live ", in: "Zoe 👍🏽 will  live with it."), 17),
            ("start of both texts", placed("It rained.", prefix: "", start: 0, in: "It rained. Then not."), 0),
            ("start of the sender's, not the copy's", placed("It rained.", prefix: "", start: 0, in: "On Monday it was dry. It rained."), nil),
            ("long quote needs no words before", placed("the town would simply have to live", prefix: nil, in: "So the town would simply have to live."), 3),
            ("two short words before, as a map sends", placed("So it is up to me", prefix: "I am. ", in: "Far away. I am. So it is up to me."), 16),
            ("one short word before, mid-text", placed("rained.", prefix: "It ", in: "Well. It rained."), nil),
            ("one short word under a heading, mid-text", placed("failed badly.", prefix: "It ", in: "By Ann.\n\nResults\n\nIt failed badly."), 21),
            ("one short word that ends the paragraph before", placed("failed badly.", prefix: "No.\n\n", in: "Did it? No.\n\nfailed badly."), nil),
            ("opening after blank lines", placed("It rained.", prefix: nil, start: 2, in: "\n\nIt rained. Then not."), 2),
            ("unspaced script", placed("東京の天気は", prefix: "今日の朝の", in: "今日の朝の東京の天気は晴れ。"), 5),
        ]
        for (label, actual, expected) in cases {
            XCTAssertEqual(actual, expected, label)
        }
    }
}

/// A voice that is wherever the test puts it.
private final class SpokenOffsetAudio: AudioPlaybackClient {
    var currentOffset: Int?
    var currentMediaTimeValue: Int?

    func prepareSpeechText(_ text: String) throws -> String { SpeechTextNormalizer.normalize(text) }
    func play(targetId: String) throws {}
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws { currentMediaTimeValue = mediaTimeMs }
    func pause() throws {}
    func stop() throws {}
    func currentCharOffset() -> Int? { currentOffset }
    func currentRecoveryCharOffset() -> Int? { currentOffset }
    func currentMediaTimeMs() -> Int? { currentMediaTimeValue }
    func currentPlaybackDurationMs() -> Int? { nil }
    func currentPlaybackPosition() -> PlaybackPosition? { nil }
    func isPlaybackComplete(targetId: String) -> Bool { false }
    func playbackStartStatus(targetId: String) -> PlaybackStartStatus { .confirmed }
    func isAwaitingRenderedAudio(targetId: String) -> Bool { false }
    func playbackTransportState(targetId: String) -> PlaybackTransportState? { nil }
    func setRemoteCommandHandlingEnabled(_ enabled: Bool) {}
}
