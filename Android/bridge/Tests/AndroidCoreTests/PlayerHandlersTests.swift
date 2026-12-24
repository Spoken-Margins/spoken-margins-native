import Testing
@testable import AndroidCore

@Suite struct PlayerHandlersTests {
    /// Kotlin's offsets count UTF-16 units, so an emoji before the sentence must not shift it.
    @Test func sentenceStartIsInUTF16() {
        let text = "Salt \u{1F9C2}\u{1F9C2} paid wages. Then came coins."
        let second = text.utf16.count - "Then came coins.".utf16.count
        #expect(PlayerHandlers.sentenceStart(in: text, utf16Offset: second + 6) == second)
        #expect(PlayerHandlers.sentenceStart(in: text, utf16Offset: 6) == 0)
        #expect(PlayerHandlers.sentenceStart(in: text, utf16Offset: 9_999) == second)
        #expect(PlayerHandlers.sentenceStart(in: "", utf16Offset: 0) == 0)
    }

    @Test func textSkipsByTheChosenUnit() {
        let text = "Salt \u{1F9C2} paid the wages of many soldiers. Then came coins.\nA new paragraph follows here."
        func at(_ word: String) -> Int { text.utf16.distance(from: text.startIndex, to: text.range(of: word)!.lowerBound) }
        func skip(_ from: Int, _ unit: String, _ forward: Bool) -> Int {
            PlayerHandlers.textSkip(in: text, utf16Offset: from, unit: unit, forward: forward)
        }
        #expect(skip(3, "sentence", true) == at("Then"))
        // Barely into a sentence, Back means the one before; well into one, its start.
        #expect(skip(at("came"), "sentence", false) == 0)
        #expect(skip(at("soldiers"), "sentence", false) == 0)
        #expect(skip(at("A new"), "sentence", false) == at("Then"))
        #expect(skip(at("Then"), "sentence", false) == 0)
        #expect(skip(3, "paragraph", true) == at("A new"))
        #expect(skip(at("follows"), "paragraph", true) == text.utf16.count)
        #expect(skip(3, "section", true) == text.utf16.count)
        #expect(skip(3, "nonsense", true) == at("Then"))
    }

    @Test func aSleepTimerFadesOverItsLastTenSeconds() {
        func phase(_ remainingMs: Int) -> PlayerHandlers.Phase {
            PlayerHandlers.sleepPhase(.init(remainingMs: remainingMs, chapter: nil, chapterStartsMs: [], positionMs: 0))
        }
        #expect(phase(120_000).phase == "running")
        #expect(phase(30_000).phase == "warning")
        #expect(abs(phase(5_000).volume - 0.5) < 0.05)
        #expect(phase(0).phase == "ended")
    }
}
