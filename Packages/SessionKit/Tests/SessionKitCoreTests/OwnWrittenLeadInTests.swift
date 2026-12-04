import XCTest
@testable import SessionKit

/// "Skip to your Margins" on a written Margin starts 30 s before it (Test Desk on #5717: it landed on the Margin).
final class OwnWrittenLeadInTests: XCTestCase {
    private func margin(ms: Int?, audioPath: String? = nil, captureKind: InterjectionCaptureKind? = .written) -> Interjection {
        var margin = Interjection(
            id: "m", itemId: "item", sessionId: "s", targetType: .item, targetId: "item",
            createdAt: Date(timeIntervalSince1970: 1_790_000_000), roughPercent: 20,
            anchor: Anchor(anchorType: ms == nil ? .text : .media, startChar: 0, endChar: 0,
                           anchorBefore: "", anchorAfter: "", mediaTimeMs: ms),
            audioPath: audioPath, audioStatus: audioPath == nil ? "none" : "ready", transcriptionStatus: "complete",
            transcript: nil, cleanedTranscript: nil, displayText: "Words", status: "active")
        margin.captureKind = captureKind
        return margin
    }

    func testAWrittenMarginStartsThirtySecondsBeforeItsPlace() {
        XCTAssertEqual(OwnWrittenLeadIn.startMs(margin(ms: 81_000)), 51_000)
        XCTAssertEqual(OwnWrittenLeadIn.startMs(margin(ms: 12_000)), 0, "never before 0:00")
    }

    func testASpokenMarginOrOneWithNoTimeIsLeftToItsMoment() {
        XCTAssertNil(OwnWrittenLeadIn.startMs(margin(ms: 81_000, audioPath: "voice.m4a", captureKind: .audio)))
        XCTAssertNil(OwnWrittenLeadIn.startMs(margin(ms: nil)))
    }
}
