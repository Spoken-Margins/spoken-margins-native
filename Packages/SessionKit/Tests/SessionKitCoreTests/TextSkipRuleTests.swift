import Foundation
import XCTest
@testable import SessionKit

/// #5535: Back and Forward on text move by sentence until the listener picks another Text Navigation unit. The stored
/// values are what the Settings picker writes, so a listener who chose paragraph or section keeps it.
final class TextSkipRuleTests: XCTestCase {
    func testNothingStoredMeansSentence() {
        XCTAssertEqual(TextSkipRule.defaultUnit, "sentence")
        XCTAssertEqual(TextSkipRule.resolved(stored: nil), "sentence")
    }

    func testAnExplicitChoiceIsKept() {
        XCTAssertEqual(TextSkipRule.supportedUnits, ["sentence", "paragraph", "section"])
        for unit in TextSkipRule.supportedUnits {
            XCTAssertEqual(TextSkipRule.resolved(stored: unit), unit)
        }
    }

    func testAValueThePickerNeverWritesFallsBackToSentence() {
        for stored in ["", " ", "Paragraph", "PARAGRAPH", "paragraph ", "words", "time_15s", "previous_segment"] {
            XCTAssertEqual(TextSkipRule.resolved(stored: stored), "sentence", "\(stored.debugDescription)")
        }
    }

    // MARK: Lock Screen, widget and headphone skips with no unit of their own

    private let surface = RuntimeCapabilityProfile(
        id: "lock-screen-widget",
        displayName: "Lock Screen / Widget",
        capabilities: ["remoteControl": ["display_snapshot", "send_transport_commands"]],
        forbiddenCapabilities: ["record_audio"]
    )

    /// Two paragraphs of two sentences each. The sentences are longer than Back's repeat window (`BackTapWindow`, about
    /// three seconds of speech), so a Back press from deep in a sentence goes to that sentence's start.
    private static let s1 = "The first sentence of the opening paragraph runs on for a good while before it stops. "
    private static let s2 = "The second sentence of the opening paragraph also takes its time to reach an end.\n"
    private static let s3 = "The third sentence opens the second paragraph and keeps going for quite some words. "
    private static let s4 = "The fourth sentence closes the second paragraph after a long and winding stretch."
    private let text = s1 + s2 + s3 + s4
    private var secondSentence: Int { Self.s1.count }
    private var secondParagraph: Int { (Self.s1 + Self.s2).count }
    private var fourthSentence: Int { (Self.s1 + Self.s2 + Self.s3).count }
    private var deepInFourthSentence: Int { fourthSentence + 70 }

    private final class HeldAudio: AudioPlaybackClient {
        var charOffset = 0
        var plays: [Int] = []
        func prepareSpeechText(_ text: String) throws -> String { text }
        func play(targetId: String) throws { try play(targetId: targetId, from: 0) }
        func play(targetId: String, from charOffset: Int) throws {
            self.charOffset = charOffset
            plays.append(charOffset)
        }
        func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {}
        func currentPlaybackPosition() -> PlaybackPosition? {
            PlaybackPosition(textStart: charOffset, textEnd: charOffset + 1, anchorConfidence: .textRange)
        }
        func currentCharOffset() -> Int? { charOffset }
        func currentMediaTimeMs() -> Int? { nil }
        func pause() throws {}
        func stop() throws {}
    }

    private func dispatcher(defaultSkipUnit: String? = nil) throws -> (CompactControlDispatcher, HeldAudio) {
        let profile = RuntimeCapabilityProfile(
            id: "phone-tablet-online",
            displayName: "Phone/Tablet Online",
            capabilities: [
                "sync": ["canonical_persistence"],
                "playback": ["realtime_tts"],
                "timeline": ["chapter_timing"]
            ]
        )
        let item = Item(id: "item-skip", title: "Skip", mediaType: "text", text: text, externalReference: nil, status: "ready")
        let audio = HeldAudio()
        let engine = SessionEngine(profile: profile, repository: InMemorySessionRepository(items: [item.id: item]), audio: audio)
        _ = try engine.startSession(itemId: item.id)
        let dispatcher = defaultSkipUnit.map {
            CompactControlDispatcher(surfaceProfile: surface, canonicalRuntime: engine, defaultSkipUnit: $0)
        } ?? CompactControlDispatcher(surfaceProfile: surface, canonicalRuntime: engine)
        return (dispatcher, audio)
    }

    func testWithNoUnitGivenForwardAndBackMoveOneSentence() throws {
        let (dispatcher, audio) = try dispatcher()
        audio.charOffset = 0
        _ = try dispatcher.dispatch(.skipForward)
        XCTAssertEqual(audio.plays.last, secondSentence, "Forward goes to the next sentence, not the next paragraph")

        audio.charOffset = deepInFourthSentence
        _ = try dispatcher.dispatch(.skipBack)
        XCTAssertEqual(audio.plays.last, fourthSentence, "Back goes to the start of this sentence, not the paragraph")
    }

    func testAChosenParagraphUnitStillMovesByParagraph() throws {
        let (dispatcher, audio) = try dispatcher(defaultSkipUnit: "paragraph")
        audio.charOffset = 0
        _ = try dispatcher.dispatch(.skipForward)
        XCTAssertEqual(audio.plays.last, secondParagraph)

        audio.charOffset = deepInFourthSentence
        _ = try dispatcher.dispatch(.skipBack)
        XCTAssertEqual(audio.plays.last, secondParagraph)
    }

    func testAUnitSentWithTheCommandWinsOverTheDefault() throws {
        let (dispatcher, audio) = try dispatcher(defaultSkipUnit: "paragraph")
        audio.charOffset = 0
        _ = try dispatcher.dispatch(.skipForward, unit: "sentence")
        XCTAssertEqual(audio.plays.last, secondSentence)
    }
}
