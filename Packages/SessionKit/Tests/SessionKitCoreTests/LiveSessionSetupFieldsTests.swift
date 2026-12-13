import Foundation
import XCTest
@testable import SessionKit

/// #4678: which fields each kind shows, the picker's short labels, the ended card's chip and count, and the practice.
final class LiveSessionSetupFieldsTests: XCTestCase {
    typealias Fields = LiveSessionSetupFields

    func testSetupFieldsForEveryKind() {
        let table: [(ElsewhereKind, Fields.Clock, Fields.Place)] = [
            (.meeting, .behindTap, .hidden),
            (.audiobook, .shown, .shown),
            (.paper, .hidden, .shown),
            (.other, .shown, .shown),
        ]
        XCTAssertEqual(table.count, ElsewhereKind.allCases.count, "every kind has a row")
        for (kind, clock, place) in table {
            XCTAssertEqual(Fields.setup(for: kind), Fields(clock: clock, place: place), "setup, \(kind)")
        }
    }

    func testEndFieldsForEveryKind() {
        let table: [(ElsewhereKind, Fields.Clock, Fields.Place)] = [
            (.meeting, .shown, .hidden),
            (.audiobook, .shown, .shown),
            (.paper, .hidden, .shown),
            (.other, .shown, .shown),
        ]
        for (kind, clock, place) in table {
            XCTAssertEqual(Fields.end(for: kind), Fields(clock: clock, place: place), "end, \(kind)")
        }
    }

    func testSessionPaneShowsAMeetingsPlaceOnlyWhenItHasOne() {
        XCTAssertFalse(Fields.sessionPaneShowsPlace(kind: .meeting, startWhere: nil))
        XCTAssertFalse(Fields.sessionPaneShowsPlace(kind: .meeting, startWhere: ""))
        XCTAssertFalse(Fields.sessionPaneShowsPlace(kind: .meeting, startWhere: "  \n"))
        XCTAssertTrue(Fields.sessionPaneShowsPlace(kind: .meeting, startWhere: "slide 4"))
        for kind in [ElsewhereKind.audiobook, .paper, .other] {
            XCTAssertTrue(Fields.sessionPaneShowsPlace(kind: kind, startWhere: nil), "\(kind)")
        }
        XCTAssertEqual(Fields.sessionPaneClockHeading(kind: .meeting), "Meeting clock")
        XCTAssertEqual(Fields.sessionPaneClockHeading(kind: .audiobook), "Where are you now?")
    }

    /// #5628: the fourth kind has one full name everywhere it is chosen; titles use "Live session"; the stored value stays.
    func testKindNamesTitlesAndOrder() throws {
        XCTAssertEqual(ElsewhereKind.other.label, "Lecture, video or something else")
        XCTAssertEqual(ElsewhereKind.other.rawValue, "other", "sessions saved by earlier builds keep reading")
        XCTAssertEqual(ElsewhereKind.meeting.sessionTitle, "Meeting session")
        XCTAssertEqual(ElsewhereKind.audiobook.sessionTitle, "Audiobook session")
        XCTAssertEqual(ElsewhereKind.paper.sessionTitle, "Paper book session")
        XCTAssertEqual(ElsewhereKind.other.sessionTitle, "Live session")
        XCTAssertEqual(ElsewhereKind.shownOrder, [.audiobook, .paper, .meeting, .other])
        XCTAssertEqual(Set(ElsewhereKind.shownOrder), Set(ElsewhereKind.allCases))
        XCTAssertEqual(WatchSessionKind.shownOrder.map(\.rawValue), ElsewhereKind.shownOrder.map(\.rawValue), "one order on both devices")
        XCTAssertEqual(WatchSessionKind.other.label, ElsewhereKind.other.label, "one name on both devices")
        XCTAssertEqual(WatchSessionKind.other.sessionTitle, "Live session")
        XCTAssertEqual(WatchSessionKind.meeting.sessionTitle, "Meeting")
        let decoded = try JSONDecoder().decode(ElsewhereKind.self, from: Data(#""other""#.utf8))
        XCTAssertEqual(decoded, .other)
    }

    // MARK: Chip

    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func margin(_ id: String, _ text: String, at seconds: TimeInterval, spoken: Bool = false) -> LiveSessionMargin {
        LiveSessionMargin(id: id, text: text, markedAt: start.addingTimeInterval(seconds),
                          audioPath: spoken ? "SpokenMargins/interjections/\(id).m4a" : nil)
    }

    func testChipIsTheEarliestMarginWithWordsWhateverTheStoredOrder() {
        let margins = [
            margin("b", "Second thought", at: 20),
            margin("a", "  First thought \n", at: 10, spoken: true),
        ]
        XCTAssertEqual(LiveSessionLineUpPreview.chip(for: margins), .init(text: "First thought", isSpoken: true))
    }

    func testChipSkipsMarginsWithOnlyWhitespace() {
        let margins = [
            margin("a", "   ", at: 5, spoken: true),
            margin("b", "Written later", at: 9),
        ]
        XCTAssertEqual(LiveSessionLineUpPreview.chip(for: margins), .init(text: "Written later", isSpoken: false))
    }

    func testChipWithNoWordsYetSaysYourMarginAndKeepsTheEarliestKind() {
        XCTAssertEqual(LiveSessionLineUpPreview.chip(for: [margin("a", "", at: 1, spoken: true), margin("b", "", at: 2)]),
                       .init(text: "Your Margin", isSpoken: true))
        XCTAssertEqual(LiveSessionLineUpPreview.chip(for: [margin("a", "", at: 1), margin("b", "", at: 2, spoken: true)]),
                       .init(text: "Your Margin", isSpoken: false))
        XCTAssertNil(LiveSessionLineUpPreview.chip(for: []))
    }

    func testCountLabels() {
        XCTAssertEqual(LiveSessionLineUpPreview.countLabel(0), "0 Margins")
        XCTAssertEqual(LiveSessionLineUpPreview.countLabel(1), "1 Margin")
        XCTAssertEqual(LiveSessionLineUpPreview.countLabel(2), "2 Margins")
    }

    // MARK: Practice

    func testPracticeCountsDownFromThirtySeconds() {
        XCTAssertEqual(LiveSessionPractice.clock(elapsedMs: 0), "0:30")
        XCTAssertEqual(LiveSessionPractice.clock(elapsedMs: 12_000), "0:18")
        XCTAssertEqual(LiveSessionPractice.clock(elapsedMs: 29_001), "0:01")
        XCTAssertEqual(LiveSessionPractice.clock(elapsedMs: 30_000), "0:00")
        XCTAssertEqual(LiveSessionPractice.clock(elapsedMs: 95_000), "0:00", "never negative")
        XCTAssertEqual(LiveSessionPractice.accessibility(elapsedMs: 12_000), "Practice, 18 seconds left")
        XCTAssertEqual(LiveSessionPractice.accessibility(elapsedMs: 29_500), "Practice, 1 second left")
        XCTAssertEqual(LiveSessionPractice.progress(elapsedMs: 15_000), 0.5, accuracy: 0.0001)
        XCTAssertEqual(LiveSessionPractice.progress(elapsedMs: -5), 0)
        XCTAssertEqual(LiveSessionPractice.progress(elapsedMs: 60_000), 1)
    }

    func testPracticeEndsAtThirtySecondsButNotUnderARecording() {
        XCTAssertFalse(LiveSessionPractice.shouldEnd(elapsedMs: 29_999, isRecording: false))
        XCTAssertTrue(LiveSessionPractice.shouldEnd(elapsedMs: 30_000, isRecording: false))
        XCTAssertFalse(LiveSessionPractice.shouldEnd(elapsedMs: 41_000, isRecording: true))
    }
}
