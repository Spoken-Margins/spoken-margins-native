import Foundation
import XCTest
import SessionKit
import SessionKitPersistence
@testable import SessionKitFeeds
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// #4342: no note sits in a state that no pass revisits. For every `ZoteroNoteState` and each thing the listener can do
/// to the paper's entry in Zotero, passes run until nothing changes, and each note must end sent on the paper's matched
/// live entry, left as the listener made it in Zotero, or waiting on a paper Skipped lists.
final class ZoteroNoteStateInvariantTests: XCTestCase {
    private let doi = "10.1038/s41593-019-0001"
    private let day: TimeInterval = 25 * 60 * 60

    private enum Situation: CaseIterable {
        case live
        case trashed
        case trashedAndSavedAgain
        case trashedThenSavedAgain
        case deleted
        case restored
        case savedAgainThenRestored
        case savedAgainAndRestoredBeforeAPass

        /// What the note that starts `sent` ends as.
        var sentNoteEnds: ZoteroNoteState {
            switch self {
            case .trashed: return .needsCheck
            case .deleted: return .deletedInZotero
            case .live, .trashedAndSavedAgain, .trashedThenSavedAgain, .restored, .savedAgainThenRestored,
                 .savedAgainAndRestoredBeforeAPass: return .sent
            }
        }
    }

    /// Puts one note of "gut" into `state` after the first pass and returns its Margin id. Exhaustive: a new state must
    /// be given a way in before the table runs.
    private func prepare(
        _ state: ZoteroNoteState, f: ZoteroLibraryFixture, server: FakeZoteroServer
    ) throws -> String {
        func set(_ margin: String, _ body: (inout ZoteroNoteRecord) -> Void) throws {
            try f.ledger.update(userID: server.userID) { body(&$0.notes["session-gut:\(margin)"]!) }
        }
        func noteKey(_ margin: String) throws -> String {
            try XCTUnwrap(f.ledger.account(userID: server.userID).notes["session-gut:\(margin)"]?.noteKey)
        }
        switch state {
        case .pending:
            try f.addMargin(itemId: "gut", id: "p", words: "A Margin saved after the last pass.")
            return "p"
        case .sent:
            return "s"
        case .needsCheck:
            try set("n") { $0.state = .needsCheck }
            return "n"
        case .changedInZotero:
            server.editNote(try noteKey("c"), html: "<p>The listener's own words.</p>")
            try set("c") { $0.state = .changedInZotero }
            return "c"
        case .deletedInZotero:
            server.deleteItem(try noteKey("d"))
            try set("d") { $0.state = .deletedInZotero }
            return "d"
        }
    }

    private struct Snapshot: Equatable {
        var notes: [String: ZoteroNoteRecord]
        var parentKey: String?
        var skip: ZoteroSkipReason?
    }

    func testEveryNoteStateEndsSentShownOrSkipped() async throws {
        for situation in Situation.allCases {
            let f = try ZoteroLibraryFixture()
            try f.addPDF(id: "gut", title: "Gut feelings", doi: doi)
            for id in ["s", "n", "c", "d"] { try f.addMargin(itemId: "gut", id: id, words: "Margin \(id).") }
            // A paper not in My Library, so a search falls due every day and reads what changed in Zotero.
            try f.addPDF(id: "sleep", title: "Sleep spindles", doi: "10.1016/j.neuron.2021.03.012")
            try f.addMargin(itemId: "sleep", id: "z", words: "Spindles again.")
            let server = FakeZoteroServer()
            let entry = server.addPaper(doi: doi, title: "Gut feelings")
            let api = ZoteroNotesAPI(transport: server.transport, apiKey: FakeZoteroServer.writeKey, userID: server.userID)
            let clock = ZoteroTestClock()
            func pass() async throws {
                clock.advance(day)
                let outcome = try await zoteroPass(f, server, clock: clock)
                XCTAssertNil(outcome.stop, "\(situation)")
            }
            _ = try await zoteroPass(f, server, clock: clock)
            var margins: [ZoteroNoteState: String] = [:]
            for state in ZoteroNoteState.allCases { margins[state] = try prepare(state, f: f, server: server) }

            switch situation {
            case .live: break
            case .trashed: server.trashItem(entry)
            case .trashedAndSavedAgain:
                server.trashItem(entry)
                server.addPaper(doi: doi, title: "Gut feelings")
            case .trashedThenSavedAgain:
                server.trashItem(entry)
                try await pass()
                server.addPaper(doi: doi, title: "Gut feelings")
            case .deleted: server.deleteItem(entry)
            case .restored:
                server.trashItem(entry)
                try await pass()
                server.restoreItem(entry)
            case .savedAgainThenRestored:
                server.trashItem(entry)
                try await pass()
                server.addPaper(doi: doi, title: "Gut feelings")
                try await pass()
                server.restoreItem(entry)
            case .savedAgainAndRestoredBeforeAPass:
                server.trashItem(entry)
                try await pass()
                server.addPaper(doi: doi, title: "Gut feelings")
                server.restoreItem(entry)
            }

            func snapshot() throws -> Snapshot {
                let account = try f.ledger.account(userID: server.userID)
                return Snapshot(
                    notes: account.notes.filter { $0.value.itemId == "gut" }, parentKey: account.papers["gut"]?.parentKey,
                    skip: account.papers["gut"]?.skip
                )
            }
            var quiet = false
            var last = try snapshot()
            for _ in 0..<5 {
                try await pass()
                let now = try snapshot()
                if now == last { quiet = true; break }
                last = now
            }
            XCTAssertTrue(quiet, "\(situation): still changing after 5 passes")

            let account = try f.ledger.account(userID: server.userID)
            let report = ZoteroSyncReport(account: account)
            let skipped = report.skipped
            let paper = try XCTUnwrap(account.papers["gut"])
            for state in ZoteroNoteState.allCases {
                let label = "\(situation), started \(state)"
                let note = try XCTUnwrap(account.notes["session-gut:\(margins[state]!)"], label)
                switch report.shown(note) {
                case .counted:
                    XCTAssertTrue(note.isInZotero, label)
                    if note.state == .sent {
                        let parent = try XCTUnwrap(paper.parentKey, label)
                        XCTAssertEqual(note.parentKey, parent, "\(label): sent on the paper's matched entry")
                        XCTAssertEqual(server.notes.first { $0.key == note.noteKey }?.parentKey, parent, label)
                        let live = try await api.note(key: parent)
                        XCTAssertFalse(live.deleted, "\(label): the matched entry is live")
                    }
                case .deletedByListener:
                    XCTAssertEqual(note.state, .deletedInZotero, label)
                case .skippedPaper(let reason):
                    let rows: [ZoteroSkippedRow]
                    switch reason {
                    case .notInMyLibrary: rows = skipped.notInMyLibrary
                    case .severalEntries: rows = skipped.severalEntries
                    case .noDOI: rows = skipped.noDOI
                    case .refused: rows = skipped.refused
                    }
                    XCTAssertTrue(rows.contains { $0.itemId == "gut" }, "\(label): its paper is on Skipped")
                case .waiting:
                    XCTFail("\(label): left \(note.state) with no pass to revisit it (paper entry \(paper.parentKey ?? "none"))")
                }
                if state == .sent { XCTAssertEqual(note.state, situation.sentNoteEnds, label) }
                if state == .deletedInZotero { XCTAssertEqual(note.state, .deletedInZotero, "\(label): never recreated") }
            }
        }
    }
}
