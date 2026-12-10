import Foundation
import XCTest
import SessionKit
@testable import SessionKitFeeds

/// #4342: the page state, the caption in its order, Skipped, Notes & Files' row, the preview and the first-send question.
final class ZoteroSyncReportTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_796_000_000)
    private func time(_ date: Date) -> String { date == at ? "10:42" : "10:43" }

    private func note(_ item: String, _ state: ZoteroNoteState, sentAt: Date? = nil, gone: Bool? = nil, digest: String = "d",
                      sentDigest: String? = "d", page: Int? = 14, preview: String = "Ask Lena.") -> ZoteroNoteRecord {
        ZoteroNoteRecord(itemId: item, noteKey: state == .pending ? nil : "K\(item)", version: 1, sentAt: sentAt, inputsDigest: digest,
                         sentPlainDigest: state == .pending ? nil : sentDigest, state: state, page: page, preview: preview, marginGone: gone)
    }

    private func paper(_ title: String, doi: String? = "10.1/x", skip: ZoteroSkipReason? = nil, entries: Int? = nil,
                       arxiv: String? = nil, authors: [String] = [], year: Int? = nil) -> ZoteroPaperRecord {
        ZoteroPaperRecord(title: title, authors: authors, year: year, doi: doi, arxivId: arxiv, parentKey: skip == nil ? "P" : nil,
                          skip: skip, entryCount: entries)
    }

    // MARK: Page state

    func testPageStateOrder() {
        let write = ZoteroKeyAccess(userID: 1, username: nil, library: true, notes: true, write: true)
        let read = ZoteroKeyAccess(userID: 1, username: nil, library: true, notes: false, write: false)
        XCTAssertEqual(ZoteroPageState.resolve(keyDigest: nil, userID: 1, access: write, refusedKeyDigest: nil), .notConnected)
        XCTAssertEqual(ZoteroPageState.resolve(keyDigest: "k", userID: nil, access: write, refusedKeyDigest: nil), .notConnected)
        XCTAssertEqual(ZoteroPageState.resolve(keyDigest: "k", userID: 0, access: write, refusedKeyDigest: nil), .notConnected)
        XCTAssertEqual(ZoteroPageState.resolve(keyDigest: "k", userID: 1, access: nil, refusedKeyDigest: "k"), .checking)
        XCTAssertEqual(ZoteroPageState.resolve(keyDigest: "k", userID: 1, access: read, refusedKeyDigest: "k"), .readOnly)
        XCTAssertEqual(ZoteroPageState.resolve(keyDigest: "k", userID: 1, access: write, refusedKeyDigest: "k"), .refused)
        XCTAssertEqual(ZoteroPageState.resolve(keyDigest: "new", userID: 1, access: write, refusedKeyDigest: "k"), .sending,
                       "a new key clears the refusal")
        XCTAssertEqual(ZoteroPageState.resolve(keyDigest: "k", userID: 1, access: write, refusedKeyDigest: nil), .sending)
    }

    // MARK: Caption

    private func caption(
        enabled: Bool = true, report: ZoteroSyncReport?, unreadable: Bool = false, sending: ZoteroPassProgress? = nil,
        stop: ZoteroPassStop? = nil, refused: Int = 0, sent: Bool = false
    ) -> ZoteroCaption {
        var outcome = ZoteroPassOutcome()
        outcome.stop = stop
        outcome.refusedNotes = refused
        outcome.created = sent ? 1 : 0
        return ZoteroSyncReport.caption(enabled: enabled, report: report, ledgerUnreadable: unreadable, sending: sending, lastOutcome: outcome)
    }

    func testCaptionsInOrder() {
        var account = ZoteroLedgerAccount(lastSentAt: at, lastCheckedAt: at.addingTimeInterval(60))
        for i in 0..<12 { account.notes["s:\(i)"] = note(i < 9 ? "a\(i % 3)" : "b", .sent, sentAt: at) }
        account.notes["s:p"] = note("c", .pending)
        for id in ["a0", "a1", "a2", "b", "c"] { account.papers[id] = paper("Paper \(id)") }
        let report = ZoteroSyncReport(account: account)
        XCTAssertEqual(report.noteCount, 12)
        XCTAssertEqual(report.paperCount, 4)

        let rows: [(ZoteroCaption, String?, Bool)] = [
            (caption(enabled: false, report: report), "Off \u{00B7} 12 notes stay in Zotero", false),
            (caption(enabled: false, report: ZoteroSyncReport(account: ZoteroLedgerAccount())), nil, false),
            (caption(report: nil), nil, false),
            (caption(report: report, unreadable: true, sending: .init(done: 1, total: 12)), "Can\u{2019}t start: the record of sent notes couldn\u{2019}t be read", true),
            (caption(report: report, sending: .init(done: 1, total: 12), stop: .http(503)), "Sending \u{00B7} 1 of 12", false),
            (caption(report: report, stop: .http(503), refused: 2), "Zotero error (HTTP 503) \u{00B7} trying again soon", true),
            (caption(report: report, stop: .rateLimited(retryAfter: 5), refused: 2), "Zotero didn\u{2019}t take 2 notes \u{00B7} trying again soon", true),
            (caption(report: report, stop: .rateLimited(retryAfter: 5)), "Zotero asked to slow down \u{00B7} trying again soon", false),
            (caption(report: report, stop: .backoff(5)), "Zotero asked to slow down \u{00B7} trying again soon", false),
            (caption(report: report, stop: .offline), "Offline \u{00B7} 1 waiting", false),
            (caption(report: report, sent: true), "12 notes on 4 papers \u{00B7} sent 10:42", false),
            (caption(report: report), "12 notes on 4 papers \u{00B7} checked 10:43", false),
            (caption(report: report, stop: .unreadableReply), "Zotero error \u{00B7} trying again soon", true),
        ]
        for (caption, text, failure) in rows {
            XCTAssertEqual(caption.text(formatTime: time), text, "\(caption)")
            XCTAssertEqual(caption.isFailure, failure, "\(caption)")
        }
        XCTAssertTrue(caption(report: report, sending: .init(done: 1, total: 12)).showsProgress)
        XCTAssertTrue(caption(report: report, stop: .offline).showsOfflineGlyph)

        // Offline with nothing waiting; nothing on any paper; every paper skipped.
        XCTAssertEqual(caption(report: ZoteroSyncReport(account: ZoteroLedgerAccount()), stop: .offline).text(), "Offline")
        XCTAssertEqual(caption(report: ZoteroSyncReport(account: ZoteroLedgerAccount())), .none)
        var skippedOnly = ZoteroLedgerAccount(lastCheckedAt: at)
        skippedOnly.notes["s:1"] = note("x", .pending)
        skippedOnly.papers["x"] = paper("X", skip: .notInMyLibrary)
        XCTAssertTrue(ZoteroSyncReport(account: skippedOnly).everyPaperSkipped)
        XCTAssertEqual(caption(report: ZoteroSyncReport(account: skippedOnly)), .none)
        // Singular.
        var one = ZoteroLedgerAccount(lastSentAt: at)
        one.notes["s:1"] = note("x", .sent, sentAt: at)
        one.papers["x"] = paper("X")
        XCTAssertEqual(caption(report: ZoteroSyncReport(account: one), sent: true).text(formatTime: time), "1 note on 1 paper \u{00B7} sent 10:42")
        XCTAssertEqual(caption(enabled: false, report: ZoteroSyncReport(account: one)).text(), "Off \u{00B7} 1 note stays in Zotero")
    }

    func testDefaultTimeFormatIsUsable() {
        XCTAssertFalse(ZoteroCaption.sent(notes: 1, papers: 1, at: at).text()?.isEmpty ?? true)
    }

    // MARK: Skipped

    func testSkippedRowsAndCaptions() throws {
        var account = ZoteroLedgerAccount()
        account.papers = [
            "sleep": paper("Sleep spindles and memory consolidation", doi: "10.1016/j.neuron.2021.03.012", skip: .notInMyLibrary),
            "bayes": paper("A field guide to Bayesian workflow", doi: nil, skip: .notInMyLibrary, arxiv: "2011.01808"),
            "lecture": paper("Week 6 lecture: neural coding", doi: nil, skip: .noDOI),
            "dup": paper("Duplicated", doi: "10.1/dup", skip: .severalEntries, entries: 2),
            "ref": paper("Refused one", doi: "10.1/ref", skip: .refused),
            "orphan": paper("No Margins left", skip: .notInMyLibrary),
            "ok": paper("Fine"),
        ]
        for id in ["sleep", "bayes", "lecture", "dup", "ref"] { account.notes["s:\(id)"] = note(id, .pending) }
        account.notes["s:orphan"] = note("orphan", .sent, gone: true)
        account.notes["s:edited"] = note("ok", .changedInZotero)
        account.notes["s:gone2"] = note("ok", .sent, gone: true)
        let skipped = ZoteroSyncReport(account: account).skipped
        XCTAssertEqual(skipped.notInMyLibrary.map(\.title), ["A field guide to Bayesian workflow", "Sleep spindles and memory consolidation"])
        XCTAssertEqual(skipped.notInMyLibrary.map(\.caption), ["arXiv 2011.01808", "DOI 10.1016/j.neuron.2021.03.012"])
        XCTAssertEqual(skipped.notInMyLibrary.map(\.action), [.open(URL(string: "https://arxiv.org/abs/2011.01808")!),
                                                              .open(URL(string: "https://doi.org/10.1016/j.neuron.2021.03.012")!)])
        XCTAssertEqual(skipped.severalEntries.first?.caption, "2 entries with DOI 10.1/dup")
        XCTAssertNil(skipped.severalEntries.first?.action)
        XCTAssertEqual(skipped.noDOI.first?.caption, "PDF")
        XCTAssertEqual(skipped.noDOI.first?.action, .addDOI)
        XCTAssertEqual(skipped.refused.first?.caption, "DOI 10.1/ref")
        XCTAssertEqual(skipped.paperCount, 5, "a paper whose Margins are all gone isn't counted")
        XCTAssertEqual(skipped.editedInZotero, 1)
        XCTAssertEqual(skipped.onDeletedMargins, 2)
        XCTAssertEqual(skipped.title, "5 papers skipped")
        XCTAssertEqual(skipped.caption, "2 not in My Library \u{00B7} 1 with more than one entry \u{00B7} 1 has no DOI \u{00B7} 1 refused by Zotero \u{00B7} 1 note left as it is \u{00B7} 2 notes on deleted Margins")
    }

    func testSkippedTitleAndCaptionMixes() {
        func skipped(_ change: (inout ZoteroSkipped) -> Void) -> ZoteroSkipped {
            var value = ZoteroSkipped()
            change(&value)
            return value
        }
        let row = ZoteroSkippedRow(itemId: "x", title: "X", caption: "PDF", action: nil)
        let empty = ZoteroSkipped()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(empty.title)
        let one = skipped { $0.noDOI = [row] }
        XCTAssertEqual(one.title, "1 paper skipped")
        XCTAssertEqual(one.caption, "1 has no DOI")
        let two = skipped { $0.noDOI = [row, row] }
        XCTAssertEqual(two.caption, "2 have no DOI")
        let notesOnly = skipped { $0.editedInZotero = 1; $0.onDeletedMargins = 2 }
        XCTAssertEqual(notesOnly.title, "1 note left as it is")
        XCTAssertEqual(notesOnly.caption, "2 notes on deleted Margins")
        let deletedOnly = skipped { $0.onDeletedMargins = 1 }
        XCTAssertEqual(deletedOnly.title, "1 note on a deleted Margin")
        XCTAssertEqual(deletedOnly.caption, "")
        let edited = skipped { $0.editedInZotero = 3 }
        XCTAssertEqual(edited.title, "3 notes left as they are")
        let tie = skipped { $0.notInMyLibrary = [row]; $0.noDOI = [row] }
        XCTAssertEqual(tie.largestReason, "1 not in My Library", "a tie goes to the caption's order")
        let larger = skipped { $0.notInMyLibrary = [row]; $0.severalEntries = [row, row] }
        XCTAssertEqual(larger.largestReason, "2 with more than one entry")
    }

    func testDestinationSummary() {
        var account = ZoteroLedgerAccount()
        for i in 0..<12 { account.notes["s:\(i)"] = note("ok", .sent, sentAt: at) }
        account.papers["ok"] = paper("Fine")
        XCTAssertEqual(ZoteroSyncReport(account: account).destinationSummary(pageState: .sending).text, "12 notes")
        for (id, skip) in [("a", ZoteroSkipReason.notInMyLibrary), ("b", .notInMyLibrary), ("c", .noDOI)] {
            account.papers[id] = paper(id, skip: skip)
            account.notes["s:\(id)"] = note(id, .pending)
        }
        let report = ZoteroSyncReport(account: account)
        XCTAssertEqual(report.destinationSummary(pageState: .sending).text, "12 notes \u{00B7} 3 papers skipped (2 not in My Library)")
        XCTAssertFalse(report.destinationSummary(pageState: .sending).isFailure)
        XCTAssertEqual(report.destinationSummary(pageState: .refused).text, "Paused: Zotero stopped taking the key")
        XCTAssertEqual(report.destinationSummary(pageState: .readOnly).text, "Paused: this key can\u{2019}t add notes")
        XCTAssertTrue(report.destinationSummary(pageState: .readOnly).isFailure)
        var single = ZoteroLedgerAccount()
        single.notes["s:1"] = note("ok", .sent)
        single.notes["s:2"] = note("z", .pending)
        single.papers["ok"] = paper("Fine")
        single.papers["z"] = paper("Z", skip: .noDOI)
        XCTAssertEqual(ZoteroSyncReport(account: single).destinationSummary(pageState: .sending).text, "1 note \u{00B7} 1 paper skipped (1 has no DOI)")
    }

    // MARK: Preview

    func testPreviewIsTheNewestSentNotesPaper() throws {
        var account = ZoteroLedgerAccount()
        account.papers["gut"] = paper("Gut feelings: the microbiome\u{2013}brain axis", authors: ["John F. Cryan", "Dinan, Ted"], year: 2019)
        account.papers["old"] = paper("Older paper")
        for i in 0..<3 { account.notes["g:\(i)"] = note("gut", .sent, sentAt: at.addingTimeInterval(Double(i)), preview: "Earlier \(i)") }
        account.notes["g:new"] = note("gut", .changedInZotero, sentAt: at.addingTimeInterval(500))
        account.notes["g:newest"] = note("gut", .sent, sentAt: at.addingTimeInterval(100), page: 14, preview: "Ask Lena whether the mouse result held up.")
        account.notes["o:1"] = note("old", .sent, sentAt: at.addingTimeInterval(50))
        let preview = try XCTUnwrap(ZoteroSyncReport(account: account).preview)
        XCTAssertEqual(preview.title, "Gut feelings: the microbiome\u{2013}brain axis")
        XCTAssertEqual(preview.metaLine, "Cryan & Dinan \u{00B7} 2019 \u{00B7} 5 notes")
        XCTAssertEqual(preview.pageLabel, "P. 14")
        XCTAssertEqual(preview.words, "Ask Lena whether the mouse result held up.")
        XCTAssertEqual(preview.accessibilityLabel,
                       "Newest in Zotero: Gut feelings: the microbiome\u{2013}brain axis, 5 notes. Page 14: Ask Lena whether the mouse result held up.")
        XCTAssertNil(ZoteroSyncReport(account: ZoteroLedgerAccount()).preview)
        XCTAssertTrue(ZoteroSyncReport(account: ZoteroLedgerAccount()).showsPreview, "the faint preview when nothing is on any paper")
        var pendingOnly = ZoteroLedgerAccount()
        pendingOnly.notes["p:1"] = note("x", .pending)
        XCTAssertFalse(ZoteroSyncReport(account: pendingOnly).showsPreview)
    }

    func testAuthorLines() {
        XCTAssertNil(ZoteroWords.authorLine([]))
        XCTAssertEqual(ZoteroWords.authorLine(["John F. Cryan"]), "Cryan")
        XCTAssertEqual(ZoteroWords.authorLine(["Cryan, John F.", "Ted Dinan"]), "Cryan & Dinan")
        XCTAssertEqual(ZoteroWords.authorLine(["A Smith", "B Jones", "C Lee"]), "Smith et al.")
        XCTAssertEqual(ZoteroWords.authorLine(["  ", "B Jones"]), "Jones")
    }

    // MARK: First send

    func testFirstSendCountsAndWhenItIsAsked() {
        let gathering = ZoteroGathering(margins: (0..<214).map { i in
            ZoteroMargin(sessionId: "s", marginId: "m\(i)", itemId: "p\(i % 38)", words: "w", passage: "", page: nil, isWritten: true, recordedAt: nil)
        })
        let question = ZoteroFirstSend(gathering: gathering)
        XCTAssertEqual(question.title, "Send 214 Margins to 38 papers in Zotero?")
        XCTAssertEqual(question.sendButton, "Send 214 Margins")
        XCTAssertEqual(ZoteroFirstSend.message, "They stay in Zotero if you turn this off.")
        let single = ZoteroFirstSend(gathering: ZoteroGathering(margins: [gathering.margins[0]]))
        XCTAssertEqual(single.title, "Send 1 Margin to 1 paper in Zotero?")

        XCTAssertTrue(ZoteroFirstSend.isNeeded(account: ZoteroLedgerAccount(), gathering: gathering))
        XCTAssertFalse(ZoteroFirstSend.isNeeded(account: ZoteroLedgerAccount(), gathering: ZoteroGathering()), "nothing to send: no dialog")
        XCTAssertFalse(ZoteroFirstSend.isNeeded(account: ZoteroLedgerAccount(firstSendAnswered: true), gathering: gathering))
        var sentBefore = ZoteroLedgerAccount()
        sentBefore.notes["s:m0"] = note("p0", .sent)
        XCTAssertFalse(ZoteroFirstSend.isNeeded(account: sentBefore, gathering: gathering), "the same account again: no dialog")

        XCTAssertEqual(ZoteroFirstSend.decision(account: ZoteroLedgerAccount(), gathering: gathering), .ask)
        XCTAssertEqual(ZoteroFirstSend.decision(account: ZoteroLedgerAccount(), gathering: ZoteroGathering()), .settleWithoutAsking,
                       "switched on with nothing to send: settled with no dialog, so a later Margin is sent")
        XCTAssertEqual(ZoteroFirstSend.decision(account: ZoteroLedgerAccount(firstSendAnswered: true), gathering: ZoteroGathering()), .send)
        XCTAssertEqual(ZoteroFirstSend.decision(account: sentBefore, gathering: gathering), .send)
        XCTAssertEqual(ZoteroFirstSend.decision(account: ZoteroLedgerAccount(), gathering: gathering, settledWhileOn: true), .send,
                       "settled by an empty pass and still on: a later Margin is sent")
    }
}
