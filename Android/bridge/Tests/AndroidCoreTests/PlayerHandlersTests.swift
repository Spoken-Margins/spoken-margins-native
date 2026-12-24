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
