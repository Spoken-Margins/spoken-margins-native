import Foundation
import XCTest
import SessionKit
import SessionKitPersistence
@testable import SessionKitFeeds
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// #4342: one pass against `FakeZoteroServer` and a real SQLite Library: the journey, the ledger, and every device
/// condition in the Design (network errors, 403, 429, `Backoff`, 5xx, 412, 404, refused objects, a lost write, relaunch,
/// burst, long source).
final class ZoteroNoteSyncPassTests: XCTestCase {
    private let firstDOI = "10.1038/s41593-019-0001"
    private let secondDOI = "10.1016/j.neuron.2021.03.012"

    private func account(_ f: ZoteroLibraryFixture, _ server: FakeZoteroServer) throws -> ZoteroLedgerAccount {
        try f.ledger.account(userID: server.userID)
    }

    /// Two PDFs with DOIs, the first in My Library with two Margins, the second not there.
    private func journeyLibrary() throws -> (ZoteroLibraryFixture, FakeZoteroServer, String) {
        let f = try ZoteroLibraryFixture()
        try f.addPDF(id: "gut", title: "Gut feelings", doi: firstDOI)
        try f.addMargin(itemId: "gut", id: "m1", words: "Ask Lena whether the mouse result held up.")
        try f.addMargin(itemId: "gut", id: "m2", words: "Compare with the 2017 review.")
        try f.addPDF(id: "sleep", title: "Sleep spindles", doi: secondDOI)
        try f.addMargin(itemId: "sleep", id: "m3", words: "Spindles again.")
        let server = FakeZoteroServer()
        let parent = server.addPaper(doi: firstDOI.uppercased(), title: "Gut feelings")
        return (f, server, parent)
    }

    // MARK: Journey and ledger

    func testJourneySendsTwoNotesAndSkipsThePaperNotInMyLibrary() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertNil(outcome.stop)
        XCTAssertEqual(outcome.created, 2)
        let notes = server.notes(parent: parent)
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes.allSatisfy { $0.tags == ["Spoken Margins"] })
        XCTAssertTrue(notes.contains { $0.html.contains("Ask Lena whether the mouse result held up.") })
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.papers["sleep"]?.skip, .notInMyLibrary)
        XCTAssertEqual(ledger.papers["gut"]?.parentKey, parent)
        XCTAssertEqual(ledger.lastSentAt, clock.now)
        // Writes are only notes with a parentItem.
        for request in server.writeRequests { XCTAssertEqual(request.method, "POST"); XCTAssertEqual(request.path, "/users/\(server.userID)/items") }
        XCTAssertTrue(server.requests.allSatisfy { $0.header("Zotero-API-Version") == "3" })

        // Off and on again (a second pass): nothing is sent twice.
        server.resetRequests()
        clock.advance(60)
        let again = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(again.created, 0)
        XCTAssertEqual(server.writeRequests, [])
        XCTAssertEqual(server.requests, [], "no change and no search due: no request")
        XCTAssertEqual(server.notes.count, 2)
    }

    func testLedgerIsReadByANewInstanceAndAnUnreadableFileIsAnError() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        try f.ledger.recordFirstSendAnswered(userID: server.userID)
        let reopened = try ZoteroSentLedger(fileURL: f.ledgerURL).account(userID: server.userID)
        XCTAssertEqual(reopened.notes.values.filter { $0.state == .sent }.count, 2)
        XCTAssertTrue(reopened.firstSendAnswered)
        XCTAssertEqual(reopened.lastCheckedAt, clock.now)
        XCTAssertEqual(try ZoteroSentLedger(fileURL: f.ledgerURL).account(userID: 999), ZoteroLedgerAccount(), "one ledger per user ID")

        try Data("{not json".utf8).write(to: f.ledgerURL)
        server.resetRequests()
        do {
            _ = try await zoteroPass(f, server, clock: clock)
            XCTFail("an unreadable ledger is an error, never an empty ledger")
        } catch {
            XCTAssertEqual(error as? ZoteroSentLedger.LedgerError, .unreadable)
        }
        XCTAssertEqual(server.requests, [], "nothing is sent on an unreadable ledger")
        XCTAssertEqual(String(decoding: try Data(contentsOf: f.ledgerURL), as: UTF8.self), "{not json", "and it is not overwritten")
    }

    func testRelaunchSendsNothingAgainAndKeepsWhatItKnew() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        try f.ledger.recordFirstSendAnswered(userID: server.userID)
        let before = try account(f, server)
        // A relaunch: a new ledger value over the same file and a new gather of the same Library.
        server.resetRequests()
        let relaunched = ZoteroSentLedger(fileURL: f.ledgerURL)
        let api = ZoteroNotesAPI(transport: server.transport, apiKey: FakeZoteroServer.writeKey, userID: server.userID)
        let outcome = try await ZoteroNoteSyncPass.run(gathering: try f.gather(), api: api, ledger: relaunched, now: { clock.now })
        XCTAssertEqual(outcome.created + outcome.updated, 0)
        XCTAssertEqual(server.requests, [])
        let after = try relaunched.account(userID: server.userID)
        XCTAssertEqual(after.papers["sleep"]?.skip, .notInMyLibrary)
        XCTAssertEqual(after.lastSentAt, before.lastSentAt)
        XCTAssertTrue(after.firstSendAnswered)
    }

    // MARK: Network

    func testEachOfflineErrorStopsThePassAndLosesNothing() async throws {
        let codes: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dataNotAllowed]
        for code in codes {
            let (f, server, parent) = try journeyLibrary()
            let clock = ZoteroTestClock()
            server.transportError = code
            let outcome = try await zoteroPass(f, server, clock: clock)
            XCTAssertEqual(outcome.stop, .offline, "\(code)")
            XCTAssertEqual(server.notes.count, 0)
            XCTAssertEqual(try account(f, server).notes.values.filter { $0.state == .pending }.count, 3, "\(code): nothing unsent is lost")
            XCTAssertNil(try account(f, server).lastCheckedAt, "a stopped pass hasn't checked")
            server.transportError = nil
            clock.advance(60)
            _ = try await zoteroPass(f, server, clock: clock)
            XCTAssertEqual(server.notes(parent: parent).count, 2, "\(code)")
        }
    }

    func testKeyRefusedMidPassStopsAndTheRestGoLater() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        server.beforeEachRequest = { [server] request in
            if request.httpMethod == "POST", !server.notes.isEmpty { server.refuseKey = true }
        }
        let outcome = try await zoteroPass(f, server, clock: clock, batchSize: 1)
        XCTAssertEqual(outcome.stop, .keyRefused)
        XCTAssertEqual(outcome.created, 1)
        server.beforeEachRequest = nil
        server.refuseKey = false
        _ = try await zoteroPass(f, server, clock: clock, batchSize: 1)
        XCTAssertEqual(server.notes(parent: parent).count, 2, "nothing sent twice, nothing lost")
    }

    func testKeyRefusedAtTheFirstRequest() async throws {
        let (f, server, _) = try journeyLibrary()
        server.refuseKey = true
        let outcome = try await zoteroPass(f, server, clock: ZoteroTestClock())
        XCTAssertEqual(outcome.stop, .keyRefused)
        XCTAssertEqual(server.notes.count, 0)
    }

    func testRateLimitAndBackoffStopThePass() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        server.rateLimitRetryAfter = 30
        let limited = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(limited.stop, .rateLimited(retryAfter: 30))
        XCTAssertEqual(limited.stop?.wait, 30)
        server.rateLimitRetryAfter = nil

        // A 200 carrying Backoff: that batch is recorded, then the pass stops.
        server.beforeEachRequest = { [server] request in if request.httpMethod == "POST" { server.backoff = 5 } }
        let slowed = try await zoteroPass(f, server, clock: clock, batchSize: 1)
        XCTAssertEqual(slowed.stop, .backoff(5))
        XCTAssertEqual(slowed.created, 1)
        XCTAssertEqual(try account(f, server).notes.values.filter { $0.state == .sent }.count, 1, "the accepted batch is in the ledger")
        server.beforeEachRequest = nil
        server.backoff = nil
        _ = try await zoteroPass(f, server, clock: clock, batchSize: 1)
        XCTAssertEqual(server.notes(parent: parent).count, 2)
    }

    func testServerErrorStopsThePass() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        server.serverError = 503
        let failed = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(failed.stop, .http(503))
        server.serverError = nil
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.notes(parent: parent).count, 2)
    }

    // MARK: Updates

    private func sentNoteKey(_ f: ZoteroLibraryFixture, _ server: FakeZoteroServer, _ margin: String) throws -> String {
        try XCTUnwrap(account(f, server).notes["session-gut:\(margin)"]?.noteKey)
    }

    func testAnEditUpdatesItsNoteThenASecondEditToo() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        let key = try sentNoteKey(f, server, "m1")
        try f.addMargin(itemId: "gut", id: "m1", words: "Ask Lena about the rat result.")
        server.resetRequests()
        let first = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(first.updated, 1)
        XCTAssertEqual(server.writeRequests.map(\.method), ["PATCH"])
        XCTAssertNotNil(server.writeRequests.first?.header("If-Unmodified-Since-Version"))
        XCTAssertTrue(server.notes.first { $0.key == key }!.html.contains("rat result"))
        try f.addMargin(itemId: "gut", id: "m1", words: "Ask Lena about the human result.")
        let second = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(second.updated, 1, "the stored version from the first 204 is current")
        XCTAssertTrue(server.notes.first { $0.key == key }!.html.contains("human result"))
        XCTAssertEqual(server.notes.count, 2)
    }

    func testStaleButUnchangedNoteIsRetriedOnce() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        let key = try sentNoteKey(f, server, "m1")
        server.touch(key)
        try f.addMargin(itemId: "gut", id: "m1", words: "Newer words.")
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(outcome.updated, 1)
        XCTAssertEqual(try account(f, server).notes["session-gut:m1"]?.state, .sent)
        XCTAssertTrue(server.notes.first { $0.key == key }!.html.contains("Newer words."))
    }

    func testANoteEditedInZoteroIsLeftAsItIs() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        let key = try sentNoteKey(f, server, "m1")
        server.editNote(key, html: "<p>My own words in Zotero.</p>")
        try f.addMargin(itemId: "gut", id: "m1", words: "Newer words.")
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(outcome.updated, 0)
        XCTAssertEqual(try account(f, server).notes["session-gut:m1"]?.state, .changedInZotero)
        XCTAssertEqual(server.notes.first { $0.key == key }?.html, "<p>My own words in Zotero.</p>")
        server.resetRequests()
        try f.addMargin(itemId: "gut", id: "m1", words: "Even newer words.")
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.writeRequests, [], "edits in Zotero win, every time")
    }

    func testANoteDeletedInZoteroIsNeverRecreated() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        server.deleteItem(try sentNoteKey(f, server, "m1"))
        try f.addMargin(itemId: "gut", id: "m1", words: "Newer words.")
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(try account(f, server).notes["session-gut:m1"]?.state, .deletedInZotero)
        server.resetRequests()
        try f.addMargin(itemId: "gut", id: "m1", words: "Newest words.")
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.writeRequests, [])
        XCTAssertEqual(server.notes(parent: parent).count, 1)
    }

    func testDeleteThenUndo() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        try f.addMargin(itemId: "gut", id: "m1", words: "Ask Lena whether the mouse result held up.", status: "deleted")
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(try account(f, server).notes["session-gut:m1"]?.marginGone, true)
        XCTAssertEqual(ZoteroSyncReport(account: try account(f, server)).skipped.onDeletedMargins, 1)
        XCTAssertEqual(server.notes(parent: parent).count, 2, "its note stays")
        // Undo, with the words changed meanwhile.
        try f.addMargin(itemId: "gut", id: "m1", words: "Ask Lena again.")
        let undone = try await zoteroPass(f, server, clock: clock)
        XCTAssertNil(try account(f, server).notes["session-gut:m1"]?.marginGone)
        XCTAssertEqual(ZoteroSyncReport(account: try account(f, server)).skipped.onDeletedMargins, 0)
        XCTAssertEqual(undone.updated, 1)
        XCTAssertEqual(undone.created, 0)
    }

    func testAMarginDeletedBeforeSendingIsNeverSent() async throws {
        let (f, server, parent) = try journeyLibrary()
        server.offline = true
        _ = try await zoteroPass(f, server, clock: ZoteroTestClock())
        try f.addMargin(itemId: "gut", id: "m1", words: "x", status: "deleted")
        server.offline = false
        _ = try await zoteroPass(f, server, clock: ZoteroTestClock())
        XCTAssertEqual(server.notes(parent: parent).count, 1)
        XCTAssertNil(try account(f, server).notes["session-gut:m1"])
    }

    /// Each 4xx Zotero may answer one note's update with: the note counts against its paper and the next note is still
    /// updated.
    func testARefusedUpdateDoesNotHoldBackTheNotesAfterIt() async throws {
        for status in [400, 409, 413, 428] {
            let (f, server, _) = try journeyLibrary()
            let clock = ZoteroTestClock()
            _ = try await zoteroPass(f, server, clock: clock)
            let first = try sentNoteKey(f, server, "m1")
            let second = try sentNoteKey(f, server, "m2")
            server.refuseUpdates(of: first, status: status)
            try f.addMargin(itemId: "gut", id: "m1", words: "New words on one.")
            try f.addMargin(itemId: "gut", id: "m2", words: "New words on two.")
            let outcome = try await zoteroPass(f, server, clock: clock)
            XCTAssertNil(outcome.stop, "\(status)")
            XCTAssertEqual(outcome.updated, 1, "\(status)")
            XCTAssertEqual(outcome.refusedNotes, 1, "\(status)")
            XCTAssertTrue(server.notes.first { $0.key == second }!.html.contains("New words on two."), "\(status)")
            let ledger = try account(f, server)
            XCTAssertEqual(ledger.notes["session-gut:m1"]?.state, .sent, "\(status): still waits for its update")
            XCTAssertNotEqual(ledger.notes["session-gut:m1"]?.inputsDigest, ledger.notes["session-gut:m1"]?.sentPlainDigest)
            XCTAssertEqual(ledger.notes["session-gut:m2"]?.inputsDigest, ledger.notes["session-gut:m2"]?.sentPlainDigest)
        }
    }

    func testANoteRefusedOnEveryUpdateSetsItsPaperAsideForADay() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        server.refuseUpdates(of: try sentNoteKey(f, server, "m1"), status: 400)
        try f.addMargin(itemId: "gut", id: "m1", words: "New words.")
        for _ in 0..<ZoteroNoteSyncPass.refusalLimit { _ = try await zoteroPass(f, server, clock: clock) }
        XCTAssertEqual(try account(f, server).papers["gut"]?.skip, .refused)
        server.resetRequests()
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.writeRequests, [], "set aside: not tried again until the day is up")
        clock.advance(ZoteroNoteSyncPass.refusalPause + 1)
        server.refuseUpdates(of: try sentNoteKey(f, server, "m1"), status: nil)
        let later = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(later.updated, 1)
    }

    func testServerErrorOnAnUpdateStillStopsThePass() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        server.refuseUpdates(of: try sentNoteKey(f, server, "m1"), status: 503)
        try f.addMargin(itemId: "gut", id: "m1", words: "New words on one.")
        try f.addMargin(itemId: "gut", id: "m2", words: "New words on two.")
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(outcome.stop, .http(503))
        XCTAssertEqual(outcome.updated, 0)
    }

    func testANoteEditedInZoteroStillCountsInTheProgress() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        server.editNote(try sentNoteKey(f, server, "m1"), html: "<p>My own words.</p>")
        try f.addMargin(itemId: "gut", id: "m1", words: "Newer words on one.")
        try f.addMargin(itemId: "gut", id: "m2", words: "Newer words on two.")
        let seen = ZoteroTestBox<[ZoteroPassProgress]>([])
        let api = ZoteroNotesAPI(transport: server.transport, apiKey: FakeZoteroServer.writeKey, userID: server.userID)
        _ = try await ZoteroNoteSyncPass.run(
            gathering: try f.gather(), api: api, ledger: f.ledger, now: { clock.now }, progress: { step in seen.mutate { $0.append(step) } }
        )
        XCTAssertEqual(seen.value.last, ZoteroPassProgress(done: 2, total: 2), "\(seen.value)")
    }

    /// The ledger is rewritten whole, so a pass writes it after every 10 updated notes and at its end, not after each.
    func testUpdatesWriteTheLedgerEveryTenNotesAndAtTheEnd() async throws {
        let f = try ZoteroLibraryFixture()
        try f.addPDF(id: "gut", title: "Gut feelings", doi: firstDOI)
        for number in 0..<12 { try f.addMargin(itemId: "gut", id: "m\(number)", words: "Margin \(number).") }
        let server = FakeZoteroServer()
        server.addPaper(doi: firstDOI)
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        for number in 0..<12 { try f.addMargin(itemId: "gut", id: "m\(number)", words: "Margin \(number), edited.") }
        let ledgerURL = f.ledgerURL
        let states = ZoteroTestBox<[Data]>([])
        server.beforeEachRequest = { request in
            guard request.httpMethod == "PATCH", let data = try? Data(contentsOf: ledgerURL) else { return }
            states.mutate { if $0.last != data { $0.append(data) } }
        }
        let outcome = try await zoteroPass(f, server, clock: clock)
        server.beforeEachRequest = nil
        XCTAssertEqual(outcome.updated, 12)
        XCTAssertEqual(states.value.count, 2, "the ledger as the pass began, then after the tenth update")
        let ledger = try account(f, server)
        XCTAssertTrue(ledger.notes.values.allSatisfy { $0.inputsDigest == $0.sentPlainDigest }, "the end of the pass wrote the rest")
    }

    func testACancelledUpdateRunKeepsTheUpdatesAlreadyMade() async throws {
        let (f, server, _) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        try f.addMargin(itemId: "gut", id: "m1", words: "New words on one.")
        try f.addMargin(itemId: "gut", id: "m2", words: "New words on two.")
        // The task is cancelled while the second update is on its way.
        server.resetRequests()
        server.beforeEachRequest = { [server] request in
            if request.httpMethod == "PATCH", server.writeRequests.count == 1 { server.transportError = .cancelled }
        }
        do {
            _ = try await zoteroPass(f, server, clock: clock)
            XCTFail("a cancelled pass ends with CancellationError")
        } catch is CancellationError {}
        server.beforeEachRequest = nil
        server.transportError = nil
        let ledger = try account(f, server)
        let one = try XCTUnwrap(ledger.notes["session-gut:m1"])
        XCTAssertEqual(one.inputsDigest, one.sentPlainDigest, "the first update is recorded")
        server.resetRequests()
        let next = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(next.updated, 1, "only the second is sent again")
        XCTAssertEqual(server.writeRequests.count, 1)
    }

    // MARK: Refusals

    func testARefusedObjectStaysPendingAndAddsToItsPaper() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        server.refuseNextObjects = 1
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(outcome.refusedNotes, 1)
        XCTAssertEqual(outcome.created, 1)
        XCTAssertNil(outcome.stop, "a refused object doesn't stop the pass")
        XCTAssertEqual(try account(f, server).papers["gut"]?.refusals, 0, "the batch's success came after it and reset the count")
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.notes(parent: parent).count, 2)
    }

    func testThreeRefusalsInARowSetThePaperAsideForADay() async throws {
        let f = try ZoteroLibraryFixture()
        try f.addPDF(id: "gut", doi: firstDOI)
        try f.addMargin(itemId: "gut", id: "m1", words: "One.")
        let server = FakeZoteroServer()
        let parent = server.addPaper(doi: firstDOI)
        let clock = ZoteroTestClock()
        server.refuseNextObjects = 2
        _ = try await zoteroPass(f, server, clock: clock)
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(try account(f, server).papers["gut"]?.refusals, 2)
        // A success in between resets the count.
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(try account(f, server).papers["gut"]?.refusals, 0)
        XCTAssertEqual(server.notes(parent: parent).count, 1)
        try f.addMargin(itemId: "gut", id: "m2", words: "Two.")
        server.refuseNextObjects = 3
        for _ in 0..<3 { _ = try await zoteroPass(f, server, clock: clock) }
        let paper = try XCTUnwrap(account(f, server).papers["gut"])
        XCTAssertEqual(paper.skip, .refused)
        XCTAssertEqual(paper.refusedUntil, clock.now.addingTimeInterval(24 * 60 * 60))
        XCTAssertEqual(ZoteroSyncReport(account: try account(f, server)).skipped.refused.count, 1)
        server.resetRequests()
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.requests, [], "a refused paper waits its day")
        clock.advance(24 * 60 * 60)
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.notes(parent: parent).count, 2, "and is tried again after it")
    }

    func testARefusalForAMissingParentSearchesAgain() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        server.refusedObjectCode = 400
        server.refuseNextObjects = 2
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertNil(try account(f, server).papers["gut"]?.parentKey, "a 400 clears the entry")
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.notes(parent: parent).count, 2, "the next pass finds it again and sends")
    }

    // MARK: Lost writes and adoption

    func testAWriteWhoseReplyWasLostIsAdoptedByRef() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        server.dropWriteResponses = true
        let lost = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(lost.stop, .offline)
        XCTAssertEqual(server.notes(parent: parent).count, 2, "Zotero kept them")
        XCTAssertEqual(try account(f, server).notes.values.filter { $0.state == .pending }.count, 3, "the ledger never recorded them")
        server.dropWriteResponses = false
        server.resetRequests()
        let next = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(next.adopted, 2)
        XCTAssertEqual(next.created, 0)
        XCTAssertEqual(server.writeRequests, [])
        XCTAssertEqual(server.notes(parent: parent).count, 2, "nothing sent twice")
        XCTAssertEqual(try account(f, server).notes["session-gut:m1"]?.state, .sent)
    }

    func testAReinstallAdoptsTheNotesAlreadyThere() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        try FileManager.default.removeItem(at: f.ledgerURL)
        try f.addMargin(itemId: "gut", id: "m2", words: "Changed while the app was gone.")
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(outcome.adopted, 2)
        XCTAssertEqual(outcome.created, 0)
        XCTAssertEqual(server.notes(parent: parent).count, 2)
        XCTAssertEqual(try account(f, server).notes["session-gut:m1"]?.state, .sent)
        XCTAssertEqual(try account(f, server).notes["session-gut:m2"]?.state, .changedInZotero, "different words are not overwritten")
    }

    func testAShortNoteIsNotTakenForTheAppsOwn() async throws {
        let f = try ZoteroLibraryFixture()
        try f.addPDF(id: "gut", doi: firstDOI)
        try f.addMargin(itemId: "gut", id: "m1", words: "Yes")
        let server = FakeZoteroServer()
        let parent = server.addPaper(doi: firstDOI)
        server.addNote(parent: parent, html: "<p>Yes</p>")
        server.addNote(parent: parent, html: "<p>Yes</p><p>Spoken Margin · Spoken Margins ref 0123456789ab</p>")
        let outcome = try await zoteroPass(f, server, clock: ZoteroTestClock())
        XCTAssertEqual(outcome.adopted, 0)
        XCTAssertEqual(outcome.created, 1)
        XCTAssertEqual(server.notes(parent: parent).count, 3)
    }

    func testAdoptionReadsPastTheFirstPageOfTaggedNotes() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        for number in 0..<130 { server.addNote(parent: parent, html: "<p>Other \(number)</p><p>Spoken Margins ref \(String(format: "%012x", number))</p>") }
        server.dropWriteResponses = true
        _ = try await zoteroPass(f, server, clock: clock)
        server.dropWriteResponses = false
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(outcome.adopted, 2)
        XCTAssertEqual(server.notes(parent: parent).count, 132)
    }

    // MARK: Searching

    func testAPaperFoundAtItsTenMinuteSearchIsSentInTheSamePass() async throws {
        let f = try ZoteroLibraryFixture()
        try f.addPDF(id: "sleep", doi: secondDOI)
        try f.addMargin(itemId: "sleep", id: "m1", words: "Spindles.")
        let server = FakeZoteroServer()
        server.addPaper(doi: "10.1/unrelated")
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        var paper = try XCTUnwrap(account(f, server).papers["sleep"])
        XCTAssertEqual(paper.skip, .notInMyLibrary)
        XCTAssertEqual(paper.nextSearchAt, clock.now.addingTimeInterval(600))
        let parent = server.addPaper(doi: secondDOI)
        server.resetRequests()
        clock.advance(300)
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.requests, [], "not due yet")
        clock.advance(300)
        let found = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(found.created, 1)
        XCTAssertEqual(server.notes(parent: parent).count, 1)
        paper = try XCTUnwrap(account(f, server).papers["sleep"])
        XCTAssertNil(paper.skip)
    }

    func testMissedSearchesWaitLongerAndANewMarginResetsTheWait() async throws {
        let f = try ZoteroLibraryFixture()
        try f.addPDF(id: "sleep", doi: secondDOI)
        try f.addMargin(itemId: "sleep", id: "m1", words: "Spindles.")
        let server = FakeZoteroServer()
        let clock = ZoteroTestClock()
        var waits: [TimeInterval] = []
        for _ in 0..<4 {
            _ = try await zoteroPass(f, server, clock: clock)
            let next = try XCTUnwrap(account(f, server).papers["sleep"]?.nextSearchAt)
            waits.append(next.timeIntervalSince(clock.now))
            clock.advance(next.timeIntervalSince(clock.now))
        }
        XCTAssertEqual(waits, [600, 3_600, 86_400, 86_400])
        try f.addMargin(itemId: "sleep", id: "m2", words: "Another.")
        server.resetRequests()
        clock.advance(60)
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertFalse(server.requests.isEmpty, "a new Margin makes the search due at once")
        XCTAssertEqual(try account(f, server).papers["sleep"]?.nextSearchAt, clock.now.addingTimeInterval(600))
    }

    func testAnAddedDOIIsSearchedAtOnceAndSurvivesARunningPass() async throws {
        let f = try ZoteroLibraryFixture()
        try f.addPDF(id: "lecture", title: "Week 6 lecture", bibliography: false)
        try f.addMargin(itemId: "lecture", id: "m1", words: "Neural coding.")
        try f.addPDF(id: "gut", doi: firstDOI)
        try f.addMargin(itemId: "gut", id: "m1", words: "Gut.")
        let server = FakeZoteroServer()
        server.addPaper(doi: firstDOI)
        let lectureEntry = server.addPaper(doi: "10.5555/lecture6")
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(try account(f, server).papers["lecture"]?.skip, .noDOI)
        XCTAssertFalse(try f.ledger.addDOI("not a doi", itemId: "lecture", userID: server.userID))
        // The DOI is added while a pass runs; the pass's own write keeps it.
        try f.addMargin(itemId: "gut", id: "m2", words: "Gut again.")
        server.beforeEachRequest = { [f, server] _ in
            _ = try? f.ledger.addDOI("https://doi.org/10.5555/LECTURE6", itemId: "lecture", userID: server.userID)
        }
        _ = try await zoteroPass(f, server, clock: clock)
        server.beforeEachRequest = nil
        XCTAssertEqual(try account(f, server).papers["lecture"]?.addedDOI, "10.5555/lecture6")
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.notes(parent: lectureEntry).count, 1)
        XCTAssertNil(try account(f, server).papers["lecture"]?.skip)
    }

    func testAnEntryDeletedInZoteroTakesItsNotesWithIt() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        server.deleteItem(parent)
        // The next search that falls due (the other paper's, in ten minutes) reads the deletion.
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.notes["session-gut:m1"]?.state, .deletedInZotero, "read again: 404, never recreated")
        XCTAssertEqual(ledger.papers["gut"]?.skip, .notInMyLibrary)
        XCTAssertEqual(ZoteroSyncReport(account: ledger).noteCount, 0)
    }

    func testAnEntryMovedToTheTrashTakesItsNotesWithIt() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        server.trashItem(parent)
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.notes["session-gut:m1"]?.state, .needsCheck, "in the trash with its entry: read again later")
        XCTAssertEqual(ledger.papers["gut"]?.skip, .notInMyLibrary)
        XCTAssertNil(ledger.papers["gut"]?.parentKey)
        XCTAssertEqual(ZoteroSyncReport(account: ledger).noteCount, 0)
    }

    func testAnEntryRestoredFromTheTrashGetsItsNotesBackAndTheirEditsGoOut() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        let key = try sentNoteKey(f, server, "m1")
        server.trashItem(parent)
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(ZoteroSyncReport(account: try account(f, server)).noteCount, 0, "in the trash: not counted")
        server.restoreItem(parent)
        // Nothing is pending on the paper: its notes waiting for a check make its search due on the normal schedule.
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        var ledger = try account(f, server)
        XCTAssertEqual(ledger.papers["gut"]?.parentKey, parent)
        XCTAssertNil(ledger.papers["gut"]?.skip, "back in My Library, not Skipped")
        XCTAssertEqual(ledger.notes["session-gut:m1"]?.state, .sent)
        XCTAssertEqual(ledger.notes["session-gut:m2"]?.state, .sent)
        XCTAssertEqual(ZoteroSyncReport(account: ledger).noteCount, 2)
        XCTAssertEqual(server.notes.count, 2, "nothing written twice")

        try f.addMargin(itemId: "gut", id: "m1", words: "Ask Lena about the rat result.")
        let edit = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(edit.updated, 1)
        XCTAssertTrue(server.notes.first { $0.key == key }!.html.contains("rat result"))
        ledger = try account(f, server)
        XCTAssertEqual(ledger.notes["session-gut:m1"]?.state, .sent)
    }

    func testAnEntryMergedIntoADuplicateKeepsItsNotesOnTheMaster() async throws {
        let (f, server, parent) = try journeyLibrary()
        // The master has no DOI, and the merge keeps it that way: only the notes say where the paper went.
        let master = server.addPaper(title: "Gut feelings (duplicate)")
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        let key = try sentNoteKey(f, server, "m1")
        server.mergeItem(parent, into: master)
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.notes["session-gut:m1"]?.state, .sent)
        XCTAssertEqual(ledger.notes["session-gut:m1"]?.parentKey, master)
        XCTAssertEqual(ledger.papers["gut"]?.parentKey, master)
        XCTAssertNil(ledger.papers["gut"]?.skip)
        XCTAssertEqual(ZoteroSyncReport(account: ledger).noteCount, 2)

        try f.addMargin(itemId: "gut", id: "m1", words: "Ask Lena about the rat result.")
        try f.addMargin(itemId: "gut", id: "m5", words: "A new Margin after the merge.")
        let after = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(after.updated, 1)
        XCTAssertEqual(after.created, 1)
        XCTAssertTrue(server.notes.first { $0.key == key }!.html.contains("rat result"))
        XCTAssertEqual(server.notes(parent: master).count, 3)
    }

    func testAMergeThatKeepsTheDOIMatchesTheMasterAndKeepsItsNotes() async throws {
        let (f, server, parent) = try journeyLibrary()
        let master = server.addPaper(title: "Gut feelings (duplicate)")
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        server.mergeItem(parent, into: master, fields: ["DOI"])
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.papers["gut"]?.parentKey, master)
        XCTAssertEqual(ledger.notes.values.filter { $0.itemId == "gut" && $0.state == .sent && $0.parentKey == master }.count, 2)
        XCTAssertEqual(server.notes(parent: master).count, 2)
    }

    func testANoteTrashedOnItsOwnUnderARestoredEntryIsDeletedInZotero() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        let key = try sentNoteKey(f, server, "m1")
        server.trashItem(parent)
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        server.restoreItem(parent)
        server.trashItem(key)
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.notes["session-gut:m1"]?.state, .deletedInZotero)
        XCTAssertEqual(ledger.notes["session-gut:m2"]?.state, .sent)
    }

    func testALedgerWrittenWithGoneFromLibraryRecoversOnTheNextSearch() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        // An earlier version of this PR wrote "goneFromLibrary" and cleared the paper's entry.
        var text = try String(contentsOf: f.ledgerURL, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"state\":\"sent\"", with: "\"state\":\"goneFromLibrary\"")
        try Data(text.utf8).write(to: f.ledgerURL)
        try f.ledger.update(userID: server.userID) { account in
            account.papers["gut"]?.parentKey = nil
            account.papers["gut"]?.skip = .notInMyLibrary
            account.papers["gut"]?.nextSearchAt = clock.now
        }
        XCTAssertEqual(ZoteroSyncReport(account: try account(f, server)).noteCount, 0)
        _ = try await zoteroPass(f, server, clock: clock)
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.papers["gut"]?.parentKey, parent)
        XCTAssertEqual(ZoteroSyncReport(account: ledger).noteCount, 2)
    }

    /// Five Margins on "gut", sent to its entry E, which the listener then moves to the trash and saves again as E2 (same
    /// DOI). Returns once a pass has run with E2 in My Library.
    private func paperSavedAgainAfterItsEntryWasTrashed() async throws
        -> (f: ZoteroLibraryFixture, server: FakeZoteroServer, entry: String, again: String, clock: ZoteroTestClock, outcome: ZoteroPassOutcome) {
        let (f, server, entry) = try journeyLibrary()
        for id in ["m4", "m5", "m6"] { try f.addMargin(itemId: "gut", id: id, words: "Margin \(id) on the gut paper.") }
        let clock = ZoteroTestClock()
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.notes(parent: entry).count, 5)
        server.trashItem(entry)
        clock.advance(600)
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(try account(f, server).notes.values.filter { $0.itemId == "gut" && $0.state == .needsCheck }.count, 5)
        let again = server.addPaper(doi: firstDOI, title: "Gut feelings")
        // Gut's search after one miss waits ten minutes.
        clock.advance(600)
        let outcome = try await zoteroPass(f, server, clock: clock)
        return (f, server, entry, again, clock, outcome)
    }

    func testAPaperSavedAgainAfterItsEntryWasTrashedGetsItsNotesOnTheNewEntry() async throws {
        let (f, server, entry, again, clock, outcome) = try await paperSavedAgainAfterItsEntryWasTrashed()
        XCTAssertEqual(outcome.created, 5)
        XCTAssertEqual(server.notes(parent: again).count, 5, "the Margins go on the entry the DOI now matches")
        XCTAssertEqual(server.notes(parent: entry).count, 5, "the old notes stay in the trashed entry")
        var ledger = try account(f, server)
        XCTAssertEqual(ledger.papers["gut"]?.parentKey, again)
        XCTAssertNil(ledger.papers["gut"]?.skip)
        let gut = ledger.notes.values.filter { $0.itemId == "gut" }
        XCTAssertEqual(gut.count, 5)
        XCTAssertTrue(gut.allSatisfy { $0.state == .sent && $0.parentKey == again && $0.leftNoteKey != nil })
        XCTAssertEqual(ZoteroSyncReport(account: ledger).noteCount, 5)

        try f.addMargin(itemId: "gut", id: "m1", words: "Ask Lena about the rat result.")
        let edit = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(edit.updated, 1)
        XCTAssertEqual(edit.created, 0)
        let key = try sentNoteKey(f, server, "m1")
        let note = try XCTUnwrap(server.notes.first { $0.key == key })
        XCTAssertEqual(note.parentKey, again)
        XCTAssertTrue(note.html.contains("rat result"))
        ledger = try account(f, server)
        let report = ZoteroSyncReport(account: ledger)
        XCTAssertEqual(
            ZoteroSyncReport.caption(enabled: true, report: report, ledgerUnreadable: false, sending: nil, lastOutcome: edit),
            .sent(notes: 5, papers: 1, at: clock.now)
        )
    }

    func testEmptyingTheTrashAfterThePaperWasSavedAgainChangesNothing() async throws {
        let (f, server, entry, again, clock, _) = try await paperSavedAgainAfterItsEntryWasTrashed()
        let before = try account(f, server).notes
        server.deleteItem(entry)
        server.resetRequests()
        clock.advance(25 * 60 * 60)
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertTrue(server.requests.contains { $0.path.hasSuffix("/deleted") }, "the pass read the deletion")
        XCTAssertEqual(server.writeRequests, [])
        XCTAssertEqual(outcome.created + outcome.updated + outcome.adopted, 0)
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.notes, before)
        XCTAssertEqual(ledger.papers["gut"]?.parentKey, again)
        XCTAssertEqual(ZoteroSyncReport(account: ledger).noteCount, 5)
    }

    func testRestoringTheOldEntryAfterThePaperWasSavedAgainWritesNothingTwice() async throws {
        let (f, server, entry, again, clock, _) = try await paperSavedAgainAfterItsEntryWasTrashed()
        let before = try account(f, server).notes
        server.restoreItem(entry)
        for _ in 0..<3 {
            server.resetRequests()
            clock.advance(25 * 60 * 60)
            _ = try await zoteroPass(f, server, clock: clock)
            XCTAssertEqual(server.writeRequests, [], "no duplicate loop")
        }
        XCTAssertEqual(try account(f, server).notes, before, "the notes stay on the entry they were written to")
        XCTAssertEqual(server.notes.count, 5 + 5)

        // The listener then trashes the new entry: the paper matches the restored one, and its notes there are taken
        // back by their ref, never written a third time; the copies left on the trashed new entry are not taken.
        server.trashItem(again)
        clock.advance(25 * 60 * 60)
        let outcome = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(outcome.created, 0)
        XCTAssertEqual(outcome.adopted, 5)
        let ledger = try account(f, server)
        XCTAssertEqual(ledger.papers["gut"]?.parentKey, entry)
        let gut = ledger.notes.values.filter { $0.itemId == "gut" }
        XCTAssertTrue(gut.allSatisfy { $0.state == .sent && $0.parentKey == entry })
        XCTAssertEqual(Set(gut.compactMap(\.noteKey)), Set(server.notes(parent: entry).map(\.key)))
        XCTAssertEqual(server.notes.count, 5 + 5)
        XCTAssertEqual(ZoteroSyncReport(account: ledger).noteCount, 5)
    }

    // MARK: Background, burst, cancellation

    func testDisconnectStopsThePassBeforeItsNextRequest() async throws {
        let (f, server, _) = try journeyLibrary()
        try f.addMargin(itemId: "gut", id: "m4", words: "A third Margin on the paper.")
        let current = ZoteroTestFlag(true)
        server.beforeEachRequest = { [server] request in
            if request.httpMethod == "POST", !server.notes.isEmpty { current.set(false) }
        }
        // The first create goes, and Disconnect happens while the second is being sent.
        do {
            _ = try await zoteroPass(f, server, clock: ZoteroTestClock(), keyIsCurrent: { current.isSet }, batchSize: 1)
            XCTFail("a pass whose key is no longer current ends")
        } catch is CancellationError {}
        XCTAssertEqual(server.notes.count, 2, "no request after the key changed")
        XCTAssertEqual(try account(f, server).notes.values.filter { $0.state == .sent }.count, 2, "what went is recorded")
    }

    func testACancelledTaskSendsNothingMore() async throws {
        let (f, server, _) = try journeyLibrary()
        let gathering = try f.gather()
        let api = ZoteroNotesAPI(transport: server.transport, apiKey: FakeZoteroServer.writeKey, userID: server.userID)
        let ledger = f.ledger
        let task = Task { try await ZoteroNoteSyncPass.run(gathering: gathering, api: api, ledger: ledger) }
        task.cancel()
        do {
            _ = try await task.value
        } catch is CancellationError {}
        XCTAssertEqual(server.writeRequests, [])
    }

    func testAMarginSavedDuringAPassGoesInTheNext() async throws {
        let (f, server, parent) = try journeyLibrary()
        let clock = ZoteroTestClock()
        let gathering = try f.gather()
        try f.addMargin(itemId: "gut", id: "late", words: "Saved mid-pass.")
        _ = try await zoteroPass(f, server, clock: clock, gathering: gathering)
        XCTAssertEqual(server.notes(parent: parent).count, 2)
        _ = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(server.notes(parent: parent).count, 3)
    }

    // MARK: Long source

    func testAThousandMarginsOnAHundredPapers() async throws {
        let f = try ZoteroLibraryFixture()
        let server = FakeZoteroServer()
        for paper in 0..<100 {
            try f.addPDF(id: "p\(paper)", doi: "10.5555/long.\(paper)")
            server.addPaper(doi: "10.5555/long.\(paper)")
            for margin in 0..<10 { try f.addMargin(itemId: "p\(paper)", id: "m\(margin)", words: "Margin \(margin) on \(paper).") }
        }
        let clock = ZoteroTestClock()
        let ledger = f.ledger
        let userID = server.userID
        let sentAtSecondPost = ZoteroTestFlag(false)
        server.beforeEachRequest = { [server] request in
            guard request.httpMethod == "POST", server.writeRequests.count == 1 else { return }
            // The ledger is written after each batch: by the second create, the first 50 are in it.
            let sent = (try? ledger.account(userID: userID).notes.values.filter { $0.state == .sent }.count) ?? -1
            sentAtSecondPost.set(sent == 50)
        }
        let outcome = try await zoteroPass(f, server, clock: clock)
        server.beforeEachRequest = nil
        XCTAssertEqual(outcome.created, 1_000)
        XCTAssertEqual(server.writeRequests.count, 20)
        XCTAssertTrue(sentAtSecondPost.isSet)
        server.resetRequests()
        clock.advance(60)
        let quiet = try await zoteroPass(f, server, clock: clock)
        XCTAssertEqual(quiet.created + quiet.updated, 0)
        XCTAssertEqual(server.requests, [], "a pass with no change and no search due makes no request")
    }

    // MARK: Key absence

    func testTheKeyAppearsInNoLedgerCaptionOrError() async throws {
        let testKey = "ZTEST-KEY-7f3a"
        let (f, server, _) = try journeyLibrary()
        // The fake knows its own keys; this stands in for Zotero accepting the test key.
        let inner = server.transport
        let transport: ZoteroNotesAPI.Transport = { request in
            var request = request
            if request.value(forHTTPHeaderField: "Zotero-API-Key") == testKey {
                request.setValue(FakeZoteroServer.writeKey, forHTTPHeaderField: "Zotero-API-Key")
            }
            return try await inner(request)
        }
        let access = try await ZoteroNotesAPI.checkKey(testKey, transport: transport)
        let api = ZoteroNotesAPI(transport: transport, apiKey: testKey, userID: access.userID)
        let clock = ZoteroTestClock()
        var texts: [String] = [String(describing: access)]
        func run() async throws {
            let outcome = try await ZoteroNoteSyncPass.run(gathering: try f.gather(), api: api, ledger: f.ledger, now: { clock.now })
            let report = ZoteroSyncReport(account: try f.ledger.account(userID: access.userID))
            texts.append(String(describing: outcome))
            texts.append(ZoteroSyncReport.caption(enabled: true, report: report, ledgerUnreadable: false, sending: nil, lastOutcome: outcome).text() ?? "")
            texts.append(report.destinationSummary(pageState: .sending).text)
            texts.append(String(describing: report.skipped))
        }
        try await run()
        server.refuseKey = true
        try await run()
        server.refuseKey = false
        server.rateLimitRetryAfter = 10
        try await run()
        server.rateLimitRetryAfter = nil
        server.offline = true
        try await run()
        do { _ = try await ZoteroNotesAPI.checkKey(testKey, transport: transport) } catch { texts.append(String(describing: error)) }
        texts.append(String(decoding: try Data(contentsOf: f.ledgerURL), as: UTF8.self))
        for text in texts { XCTAssertFalse(text.contains(testKey), text) }
    }
}
