import XCTest
@testable import SessionKit

/// #5818 and the audit of #6140 on fb64991: a reply-box answer's card goes with its last visible Margin, so "Report this
/// answer" and "Stop answers through this link" are offered in the item's ⋯ menu as well, never only on the card.
final class ReplyAnswerMenuTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_777_000_000)

    private func layer(_ id: String, label: String? = "Ana", deleted: Bool = false) -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: id, packageDigest: "digest-\(id)", packageId: "package-\(id)",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Essay"), displayLabel: label, importedAt: date,
            deletedAt: deleted ? date : nil)
    }

    private func box(closed: Bool = false, ended: Bool = false, answers: [(Int, String)]) -> ReplyBoxRecord {
        ReplyBoxRecord(
            box: .random(), linkId: String(repeating: "b", count: 32), itemId: "item", sharedPackageDigest: "sha256:shared",
            createdAt: date, expiresAt: date.addingTimeInterval(30 * 86_400), cursor: 1, closed: closed,
            closedAt: closed ? date : nil, ended: ended, answers: answers.map { .init(seq: $0.0, layerId: $0.1) })
    }

    func testEveryAnswerWhoseBoxHasNotEndedIsOffered() {
        let open = box(answers: [(1, "ana")])
        let entries = ReplyAnswerMenu.entries(for: [layer("ana")], replyBoxes: [open])
        XCTAssertEqual(entries.map(\.id), ["ana"])
        XCTAssertEqual(entries.first?.boxId, open.boxId)
        XCTAssertEqual(entries.first?.seq, 1)
        XCTAssertEqual(entries.first?.heading, "Ana\u{2019}s answer")
        XCTAssertEqual(entries.first?.canStop, true)
        XCTAssertEqual(entries.first?.reportTitle, "Report this answer", "the control keeps its name")
        XCTAssertEqual(entries.first?.stopTitle, "Stop answers through this link", "the control keeps its name")

        let stopped = ReplyAnswerMenu.entries(for: [layer("ana")], replyBoxes: [box(closed: true, answers: [(1, "ana")])])
        XCTAssertEqual(stopped.map(\.canStop), [false], "a stopped box still takes a report, and offers no second stop")

        XCTAssertEqual(ReplyAnswerMenu.entries(for: [layer("ana")], replyBoxes: [box(ended: true, answers: [(1, "ana")])]), [],
                       "the server ended the box: nothing can be filed")
        XCTAssertEqual(ReplyAnswerMenu.entries(for: [layer("ana", deleted: true)], replyBoxes: [open]), [], "deleted layer")
        XCTAssertEqual(ReplyAnswerMenu.entries(for: [layer("ben")], replyBoxes: [open]), [], "a layer that came another way")
        XCTAssertEqual(ReplyAnswerMenu.entries(for: [layer("ana")], replyBoxes: []), [], "no box records")
    }

    func testTwoAnswersReadingTheSameAreToldApartAndAnUnnamedOneIsAFriend() {
        let entries = ReplyAnswerMenu.entries(
            for: [layer("a1"), layer("a2"), layer("x", label: nil)],
            replyBoxes: [box(answers: [(1, "a1"), (2, "a2")]), box(answers: [(1, "x")])])
        XCTAssertEqual(entries.map(\.heading), ["Ana\u{2019}s answer (1)", "Ana\u{2019}s answer (2)", "A friend\u{2019}s answer"])
        XCTAssertEqual(entries.map(\.seq), [1, 2, 1])
    }
}
