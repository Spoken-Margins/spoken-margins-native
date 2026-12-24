import Foundation
import XCTest
@testable import SessionKit

/// #2487 slice 1b, #2531: the Watch's side of the contract, pure. The Watch keeps a recording until the phone says
/// "filed" for its exact id and bytes; answers may be lost, repeated or out of order; the Watch always knows the
/// session; and its clock is measured, not trusted.
final class WatchContractTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func transfer(_ id: String, at offset: TimeInterval = 0, sha: String = "abc123", session: String? = nil) -> WatchMarginTransfer {
        WatchMarginTransfer(id: id, wallStart: t0.addingTimeInterval(offset), durationMs: 3_000, sessionId: session, sha256: sha)
    }

    private func answer(_ id: String, _ outcome: WatchMarginAnswer.Outcome, status: WatchMarginReceipt.Status = .stored, sha: String = "abc123", filedIn: String? = "Budget meeting", positionMs: Int? = 70_000, reason: String? = nil) -> WatchMarginAnswer {
        WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: id, sha256: sha, status: status), outcome: outcome,
            sessionId: "live-1", filedIn: filedIn, positionMs: positionMs, reason: reason
        )
    }

    private func ledgerWithOneSent(_ id: String = "m1") -> WatchMarginLedger {
        var ledger = WatchMarginLedger()
        ledger.record(transfer(id), fileName: "\(id).m4a", now: t0)
        _ = ledger.markSent(id, now: t0)
        return ledger
    }

    // MARK: #2531: keep the audio until the phone says filed

    func testTheRecordingIsKeptWhenTheTransferFinishesWithNoAnswer() {
        // The first build deleted its copy as soon as WatchConnectivity finished the transfer. Finishing the transfer
        // isn't an answer: nothing is deleted, and the Margin is still held.
        let ledger = ledgerWithOneSent()
        XCTAssertEqual(ledger.holdingIds, ["m1"])
        XCTAssertEqual(ledger.display("m1", now: t0.addingTimeInterval(1)), .savedOnWatch)
        XCTAssertEqual(ledger.display("m1", now: t0.addingTimeInterval(16)), .waitingForIPhone, "no answer within 15 seconds")
    }

    func testOnlyFiledForThatExactIdAndBytesLetsTheWatchDeleteIt() {
        var ledger = ledgerWithOneSent()
        ledger.record(transfer("m2"), fileName: "m2.m4a", now: t0)
        XCTAssertEqual(ledger.apply(answer("m2", .filed), now: t0), .filed(fileName: "m2.m4a"))
        XCTAssertEqual(ledger.holdingIds, ["m1"], "the other Margin's answer never releases this one")
        XCTAssertEqual(ledger.apply(answer("m1", .filed, sha: "different"), now: t0), .rejected, "the phone holds other bytes")
        XCTAssertEqual(ledger.holdingIds, ["m1"])
    }

    func testFiledWordsComeOnlyFromThePhonesAnswer() {
        var ledger = ledgerWithOneSent()
        XCTAssertNil(ledger.display("m1", now: t0).flatMap { if case .filed = $0 { $0 } else { nil } })
        _ = ledger.apply(answer("m1", .filed), now: t0)
        XCTAssertEqual(ledger.display("m1", now: t0)?.words, "Filed in Budget meeting, about 1:10")
        var quick = ledgerWithOneSent("q")
        _ = quick.apply(answer("q", .filed, filedIn: "a quick session", positionMs: 0), now: t0)
        XCTAssertEqual(quick.display("q", now: t0)?.words, "Filed in a quick session")
    }

    // MARK: Lost, repeated and out-of-order answers

    func testALostAnswerIsSentAgainAfterTenMinutesOnceWatchConnectivityLetsGo() {
        var ledger = ledgerWithOneSent()
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(599), inFlight: []), [], "not yet")
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(600), inFlight: ["m1"]), [], "still in WatchConnectivity's queue")
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(600), inFlight: []), ["m1"])
        XCTAssertEqual(ledger.markSent("m1", now: t0.addingTimeInterval(600))?.attempt, 2)
    }

    func testAFailedTransferIsSentAgainAtOnce() {
        var ledger = ledgerWithOneSent()
        ledger.transferFailed("m1", error: "not reachable")
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(1), inFlight: []), ["m1"])
        XCTAssertEqual(ledger.holdingIds, ["m1"], "kept")
    }

    func testAHelloThatDoesntAnswerAMarginMakesItDueAfterTenMinutes() {
        var ledger = ledgerWithOneSent()
        ledger.record(transfer("m2"), fileName: "m2.m4a", now: t0)
        _ = ledger.markSent("m2", now: t0)
        _ = ledger.markSent("m1", now: t0) // a second send with no answer: the plain wait is now 20 minutes (#6551)
        _ = ledger.markSent("m2", now: t0)
        ledger.unansweredAfterHello(answered: ["m2"], inFlight: [], now: t0.addingTimeInterval(600))
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(600), inFlight: []), ["m1"])
    }

    func testADuplicateAnswerChangesNothingAndDeletesNothingTwice() {
        var ledger = ledgerWithOneSent()
        XCTAssertEqual(ledger.apply(answer("m1", .filed), now: t0), .filed(fileName: "m1.m4a"))
        XCTAssertEqual(ledger.apply(answer("m1", .filed), now: t0), .ignored)
        XCTAssertEqual(ledger.apply(answer("m1", .alreadyFiled, status: .duplicate), now: t0), .ignored)
        XCTAssertEqual(ledger.filed.count, 1)
    }

    func testARejectionArrivingAfterFiledNeverUndoesIt() {
        // Attempt 1 arrived damaged, attempt 2 was filed, and their answers came back in the other order.
        var ledger = ledgerWithOneSent()
        _ = ledger.apply(answer("m1", .filed), now: t0)
        XCTAssertEqual(ledger.apply(answer("m1", .rejected, status: .checksumMismatch), now: t0), .ignored)
        XCTAssertEqual(ledger.display("m1", now: t0)?.words, "Filed in Budget meeting, about 1:10")
    }

    func testFiledArrivingAfterARejectionWins() {
        var ledger = ledgerWithOneSent()
        XCTAssertEqual(ledger.apply(answer("m1", .rejected, status: .incomplete), now: t0), .willResend)
        XCTAssertEqual(ledger.due(now: t0, inFlight: []), ["m1"], "a damaged transfer is sent again on its own")
        XCTAssertEqual(ledger.apply(answer("m1", .filed), now: t0), .filed(fileName: "m1.m4a"))
        XCTAssertTrue(ledger.holdingIds.isEmpty)
    }

    func testARefusalWaitsWithRetryAndDelete() {
        var ledger = ledgerWithOneSent()
        let refused = answer("m1", .rejected, status: .duplicate, reason: "You deleted this Margin on your iPhone.")
        XCTAssertEqual(ledger.apply(refused, now: t0), .rejected)
        XCTAssertEqual(ledger.display("m1", now: t0), .couldNotFile("You deleted this Margin on your iPhone."))
        XCTAssertEqual(ledger.due(now: t0.addingTimeInterval(3_600), inFlight: []), [], "never retried on its own")
        XCTAssertEqual(ledger.holdingIds, ["m1"], "never deleted on its own")
        ledger.retry("m1")
        XCTAssertEqual(ledger.due(now: t0, inFlight: []), ["m1"])
        XCTAssertEqual(ledger.delete("m1"), "m1.m4a")
        XCTAssertTrue(ledger.holdingIds.isEmpty)
    }

    func testAnAnswerAfterTheListenerDeletedTheMarginHereChangesNothing() {
        var ledger = ledgerWithOneSent()
        XCTAssertEqual(ledger.delete("m1"), "m1.m4a")
        XCTAssertEqual(ledger.apply(answer("m1", .filed), now: t0), .ignored, "no file to delete twice")
        XCTAssertTrue(ledger.filed.isEmpty)
        ledger.record(transfer("m1"), fileName: "m1.m4a", now: t0)
        XCTAssertTrue(ledger.holdingIds.isEmpty, "a deleted id never comes back")
    }

    func testARecordingLeftAfterFilingOrDeletingIsSpareNotAMarginToSend() {
        // #6521: the Watch writes the ledger before it removes the recording, so an app ended between the two leaves a
        // spare file. The next launch removes it instead of holding it again as a Margin with nowhere to go.
        var ledger = ledgerWithOneSent()
        XCTAssertFalse(ledger.isSettled("m1"), "still held: its recording is the only copy")
        XCTAssertEqual(ledger.apply(answer("m1", .filed), now: t0), .filed(fileName: "m1.m4a"))
        XCTAssertTrue(ledger.isSettled("m1"))

        var deleting = ledgerWithOneSent("m2")
        _ = deleting.delete("m2")
        XCTAssertTrue(deleting.isSettled("m2"))
        XCTAssertFalse(deleting.isSettled("never-recorded"), "an unknown recording is adopted, not removed")
    }

    func testAnAnswerForAMarginThisWatchNeverRecordedIsIgnored() {
        var ledger = WatchMarginLedger()
        XCTAssertEqual(ledger.apply(answer("stranger", .filed), now: t0), .ignored)
    }

    func testTheLedgerSurvivesARestart() throws {
        var ledger = ledgerWithOneSent()
        _ = ledger.apply(answer("m1", .rejected, status: .duplicate, reason: "no"), now: t0)
        ledger.record(transfer("m2"), fileName: "m2.m4a", now: t0)
        let data = try WatchContractCoding.encoder.encode(ledger)
        XCTAssertEqual(try WatchContractCoding.decoder.decode(WatchMarginLedger.self, from: data), ledger)
    }

    // MARK: #2964: a saved record the Watch can't use costs a row, not the app

    func testASavedLedgerWithABlankOrRepeatedIdLoadsWithoutThem() throws {
        var ledger = WatchMarginLedger()
        ledger.record(transfer("m1"), fileName: "m1.m4a", now: t0)
        ledger.record(transfer("m2"), fileName: "m2.m4a", now: t0)
        _ = ledger.apply(answer("m2", .filed), now: t0)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: WatchContractCoding.encoder.encode(ledger)) as? [String: Any])
        var held = try XCTUnwrap(json["held"] as? [[String: Any]])
        var blank = held[0]
        var blankTransfer = try XCTUnwrap(blank["transfer"] as? [String: Any])
        blankTransfer["id"] = ""
        blank["transfer"] = blankTransfer
        held.append(held[0]) // the same Margin twice: a list row needs a unique id
        held.append(blank)
        json["held"] = held
        var filed = try XCTUnwrap(json["filed"] as? [[String: Any]])
        var stillHeld = filed[0]
        stillHeld["id"] = "m1"
        filed.append(contentsOf: [filed[0], stillHeld]) // a repeat, and one the Watch still holds
        json["filed"] = filed
        let data = try JSONSerialization.data(withJSONObject: json)
        let loaded = try WatchContractCoding.decoder.decode(WatchMarginLedger.self, from: data)
        XCTAssertEqual(loaded.holdingIds, ["m1"])
        XCTAssertEqual(loaded.filed.map(\.id), ["m2"])
    }

    func testAnOlderLedgerFileMissingAListStillLoads() throws {
        var ledger = WatchMarginLedger()
        ledger.record(transfer("m1"), fileName: "m1.m4a", now: t0)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: WatchContractCoding.encoder.encode(ledger)) as? [String: Any])
        json["filed"] = nil
        json["deleted"] = nil
        let loaded = try WatchContractCoding.decoder.decode(WatchMarginLedger.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(loaded.holdingIds, ["m1"], "the Margins the Watch holds are not lost to a missing list")
    }

    func testMillisecondsNeverTrapOnAnyDouble() {
        // `Int` is 32 bits on some Watches: 25 days of milliseconds is past it, and Int(Double.nan) traps.
        XCTAssertEqual(WatchContract.milliseconds(seconds: 1.5), 1_500)
        XCTAssertEqual(WatchContract.milliseconds(seconds: .nan), 0)
        XCTAssertEqual(WatchContract.milliseconds(seconds: .infinity), 0)
        XCTAssertEqual(WatchContract.milliseconds(seconds: -5), 0)
        XCTAssertEqual(WatchContract.milliseconds(seconds: 25 * 24 * 3_600), Int(Int32.max))
        XCTAssertEqual(WatchContract.milliseconds(seconds: 1e300), Int(Int32.max))
    }

    func testTheHomeLineSurvivesAnAbsurdStartPositionAndAge() {
        var info = WatchSessionInfo(id: "live-1", kind: .meeting, title: "Meeting", owner: .phone, startedAt: .distantPast)
        let home = { (position: Int) -> WatchSessionModel.Home in
            info.startPositionMs = position
            return WatchSessionModel.Home(place: .onPhone, session: info, asOf: nil, resumable: nil, endNote: nil)
        }
        for position in [0, Int(Int32.max), Int.max] {
            XCTAssertTrue(home(position).line(now: t0).contains("about"), "a position of \(position) must not trap")
        }
    }

    // MARK: The clock

    func testTheOffsetIsTheWatchMidpointMinusThePhoneTime() throws {
        // The Watch runs two minutes ahead; the round trip took two seconds.
        let sent = t0.addingTimeInterval(120)
        let stamp = try XCTUnwrap(WatchClockStamp.measure(sentAt: sent, phoneTime: t0.addingTimeInterval(1), receivedAt: sent.addingTimeInterval(2)))
        XCTAssertEqual(stamp.offset, 120, accuracy: 0.001)
        XCTAssertNil(WatchClockStamp.measure(sentAt: sent, phoneTime: t0, receivedAt: sent.addingTimeInterval(11)), "too slow to trust")
        XCTAssertNil(WatchClockStamp.measure(sentAt: sent, phoneTime: t0, receivedAt: sent.addingTimeInterval(-1)))
    }

    func testTheTransferCarriesItsRawTimeAndTheOffsetThroughTheMetadata() throws {
        var sent = transfer("m1", at: 120, session: "live-w")
        sent.clock = WatchClockStamp(offset: 120, measuredAt: t0.addingTimeInterval(100))
        sent.attempt = 3
        let read = try XCTUnwrap(WatchMarginTransfer(metadata: sent.metadata))
        XCTAssertEqual(read, sent)
        XCTAssertTrue(PropertyListSerialization.propertyList(sent.metadata, isValidFor: .binary), "WatchConnectivity takes it")
        // The build before slice 1b sent only four keys.
        let old = try XCTUnwrap(WatchMarginTransfer(metadata: ["kind": "watchMargin", "id": "x", "wallStart": 1_800_000_000.0, "duration": 1.5]))
        XCTAssertNil(old.sessionId)
        XCTAssertNil(old.clock)
        XCTAssertEqual(old.attempt, 1)
    }

    func testALandedFileFromSliceOneAStillReads() throws {
        // Slice 1a wrote this beside a received file (JSONEncoder's default dates); one may be waiting at upgrade.
        let json = #"{"id":"left","wallStart":800000000,"durationMs":900}"#
        let read = try JSONDecoder().decode(WatchMarginTransfer.self, from: Data(json.utf8))
        XCTAssertEqual(read, WatchMarginTransfer(id: "left", wallStart: Date(timeIntervalSinceReferenceDate: 800_000_000), durationMs: 900))
        XCTAssertEqual(read.attempt, 1)
        XCTAssertEqual(read.sha256, "")
        let roundTrip = try JSONDecoder().decode(WatchMarginTransfer.self, from: JSONEncoder().encode(transfer("m", session: "s")))
        XCTAssertEqual(roundTrip, transfer("m", session: "s"))
    }

    func testEnvelopesAndRepliesRoundTripAsPropertyLists() throws {
        let envelope = WatchEnvelope(seq: 7, sentAt: t0, clock: WatchClockStamp(offset: -0.4, measuredAt: t0), message: .sessionStart(
            WatchSessionInfo(id: "live-w", kind: .paper, title: "Paper book", owner: .watch, startedAt: t0)
        ))
        XCTAssertTrue(PropertyListSerialization.propertyList(envelope.dictionary, isValidFor: .binary))
        XCTAssertEqual(WatchEnvelope(dictionary: envelope.dictionary), envelope)
        for message: WatchMessage in [.hello(holding: ["a", "b"]), .sessionEnd(id: "s", endedAt: t0), .sessionResume(id: "s"), .withdraw(id: "a"), .marginDetails(transfer("m"))] {
            let wrapped = WatchEnvelope(seq: 1, sentAt: t0, clock: nil, message: message)
            XCTAssertEqual(WatchEnvelope(dictionary: wrapped.dictionary)?.message, message)
        }
        let reply = WatchPhoneReply(phoneTime: t0, board: WatchBoard(endNotes: ["a": "b"], phoneTime: t0), answers: [answer("m1", .filed)])
        XCTAssertEqual(WatchPhoneReply(dictionary: reply.dictionary), reply)
        XCTAssertNil(WatchEnvelope(dictionary: ["something": "else"]))
    }

    // MARK: The three states

    private func board(running: WatchSessionInfo? = nil, ended: WatchSessionInfo? = nil, notes: [String: String] = [:], at offset: TimeInterval = 0) -> WatchBoard {
        WatchBoard(running: running, recentlyEnded: ended, endNotes: notes, phoneTime: t0.addingTimeInterval(offset))
    }

    private func phoneMeeting(at offset: TimeInterval = 0) -> WatchSessionInfo {
        WatchSessionInfo(id: "live-p", kind: .meeting, title: "Budget meeting", owner: .phone, startedAt: t0.addingTimeInterval(offset), startPositionMs: 0)
    }

    func testHomeSaysWhichOfTheThreeStatesItIsIn() {
        var model = WatchSessionModel()
        XCTAssertEqual(model.home(now: t0, phoneReachable: true).line(now: t0), "No session")
        XCTAssertEqual(model.home(now: t0, phoneReachable: true).symbol, "circle")
        model.apply(board(running: phoneMeeting()), receivedAt: t0)
        let onPhone = model.home(now: t0.addingTimeInterval(760), phoneReachable: true)
        XCTAssertEqual(onPhone.line(now: t0.addingTimeInterval(760)), "Budget meeting · on iPhone · about 12:40")
        XCTAssertEqual(onPhone.symbol, "iphone")
        var mine = WatchSessionModel()
        _ = mine.start(kind: .other, id: "live-w", now: t0)
        let onWatch = mine.home(now: t0, phoneReachable: false)
        XCTAssertEqual(onWatch.place, .onWatch)
        XCTAssertEqual(onWatch.symbol, "applewatch")
        XCTAssertTrue(onWatch.line(now: t0).hasPrefix("Live session · on Watch · "), "the fourth kind is titled Live session (#5628)")
        XCTAssertEqual(mine.sessionIdForMargin(now: t0), "live-w")
        XCTAssertNil(WatchSessionModel().sessionIdForMargin(now: t0), "no session: the phone files it by time")
    }

    func testAnOldBoardWithThePhoneOutOfReachSaysAsOf() {
        var model = WatchSessionModel()
        model.apply(board(running: phoneMeeting()), receivedAt: t0)
        XCTAssertNil(model.home(now: t0.addingTimeInterval(120), phoneReachable: true).asOf)
        XCTAssertNil(model.home(now: t0.addingTimeInterval(59), phoneReachable: false).asOf)
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(61), phoneReachable: false).asOf, t0)
        XCTAssertTrue(model.home(now: t0.addingTimeInterval(61), phoneReachable: false).line(now: t0).contains("as of "))
    }

    func testASessionNobodyEndedStopsShowingAfterEightHours() {
        var model = WatchSessionModel()
        model.apply(board(running: phoneMeeting()), receivedAt: t0)
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(8 * 3_600 - 1), phoneReachable: false).place, .onPhone)
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(8 * 3_600), phoneReachable: false).place, .none)
    }

    func testAWatchSessionStaysOnWatchUntilThePhoneShowsIt() {
        var model = WatchSessionModel()
        let started = model.start(kind: .meeting, id: "live-w", now: t0.addingTimeInterval(10))
        XCTAssertEqual(started.owner, .watch)
        XCTAssertEqual(started.title, "Meeting")
        model.apply(board(at: 5), receivedAt: t0.addingTimeInterval(11)) // a board from before the phone heard of it
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(12), phoneReachable: true).place, .onWatch)
        var echoed = started
        echoed.owner = .watch
        model.apply(board(running: echoed, at: 12), receivedAt: t0.addingTimeInterval(13))
        XCTAssertNil(model.local)
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(14), phoneReachable: true).place, .onWatch, "owned by the Watch")
    }

    func testThePhoneEndingASessionTheWatchStartedIsShownInWords() {
        var model = WatchSessionModel()
        _ = model.start(kind: .other, id: "live-w", now: t0)
        let note = "Other ended at 10:20, when you started Budget meeting on iPhone"
        model.apply(board(running: phoneMeeting(at: 60), notes: ["live-w": note], at: 61), receivedAt: t0.addingTimeInterval(62))
        let home = model.home(now: t0.addingTimeInterval(63), phoneReachable: true)
        XCTAssertEqual(home.session?.id, "live-p")
        XCTAssertEqual(model.endNote, note)
        XCTAssertNil(model.local)
    }

    func testALaterPhoneStartEndsTheWatchSessionEvenBeforeThePhoneSaysSo() {
        var model = WatchSessionModel()
        _ = model.start(kind: .other, id: "live-w", now: t0)
        model.apply(board(running: phoneMeeting(at: 30), at: 31), receivedAt: t0.addingTimeInterval(32))
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(33), phoneReachable: true).session?.id, "live-p")
        XCTAssertTrue(model.endNote?.contains("when you started Budget meeting on iPhone") == true)
    }

    func testAnEarlierPhoneSessionDoesNotEndALaterWatchStart() {
        var model = WatchSessionModel()
        _ = model.start(kind: .other, id: "live-w", now: t0.addingTimeInterval(100))
        model.apply(board(running: phoneMeeting(at: 0), at: 101), receivedAt: t0.addingTimeInterval(102))
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(103), phoneReachable: true).session?.id, "live-w", "the later start wins")
    }

    func testEndThenResumeWithinTenMinutes() throws {
        var model = WatchSessionModel()
        model.apply(board(running: phoneMeeting()), receivedAt: t0)
        let ended = try XCTUnwrap(model.end(now: t0.addingTimeInterval(300)))
        XCTAssertEqual(ended.id, "live-p")
        // The old board still says running; the End made here wins until the phone catches up.
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(301), phoneReachable: true).place, .none)
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(301), phoneReachable: true).resumable?.id, "live-p")
        XCTAssertNil(model.home(now: t0.addingTimeInterval(300 + 601), phoneReachable: true).resumable, "ten minutes only")
        XCTAssertEqual(model.resume(now: t0.addingTimeInterval(400)), "live-p")
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(401), phoneReachable: true).place, .onPhone)
    }

    func testAResumedPhoneSessionShowsRunningBeforeThePhoneAnswers() throws {
        // Out of range: the phone hasn't heard the Resume, and its last board still says ended.
        var model = WatchSessionModel()
        model.apply(board(running: phoneMeeting()), receivedAt: t0)
        _ = try XCTUnwrap(model.end(now: t0.addingTimeInterval(300)))
        var ended = phoneMeeting()
        ended.endedAt = t0.addingTimeInterval(300)
        model.apply(board(ended: ended, at: 301), receivedAt: t0.addingTimeInterval(302))
        XCTAssertEqual(model.resume(now: t0.addingTimeInterval(400)), "live-p")
        model.apply(board(ended: ended, at: 401), receivedAt: t0.addingTimeInterval(402)) // a board sent before it heard
        let home = model.home(now: t0.addingTimeInterval(403), phoneReachable: false)
        XCTAssertEqual(home.place, .onPhone)
        XCTAssertNil(home.resumable, "no second Resume")
        model.apply(board(running: phoneMeeting(), at: 410), receivedAt: t0.addingTimeInterval(411))
        XCTAssertNil(model.local, "the phone has it")
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(412), phoneReachable: true).place, .onPhone)
    }

    func testResumeOffersAnEndThePhoneMade() {
        var model = WatchSessionModel()
        var ended = phoneMeeting()
        ended.endedAt = t0.addingTimeInterval(100)
        model.apply(board(ended: ended, at: 101), receivedAt: t0.addingTimeInterval(102))
        XCTAssertEqual(model.home(now: t0.addingTimeInterval(200), phoneReachable: true).resumable?.id, "live-p")
    }

    func testAClockSkewOfTwoMinutesDoesNotMisplaceThePhonesTimes() {
        // The Watch runs 120 s ahead. The phone's session started at t0 by its clock, which is t0+120 on the Watch.
        var model = WatchSessionModel()
        model.clock = WatchClockStamp(offset: 120, measuredAt: t0)
        var ended = phoneMeeting()
        ended.endedAt = t0
        model.apply(board(ended: ended), receivedAt: t0.addingTimeInterval(120))
        XCTAssertNotNil(model.resumable(now: t0.addingTimeInterval(120 + 599)), "ten minutes by the phone's clock")
        XCTAssertNil(model.resumable(now: t0.addingTimeInterval(120 + 601)))
    }

    func testTheModelSurvivesARestart() throws {
        var model = WatchSessionModel()
        _ = model.start(kind: .audiobook, id: "live-w", now: t0)
        model.apply(board(running: phoneMeeting(at: -10)), receivedAt: t0)
        let data = try WatchContractCoding.encoder.encode(model)
        XCTAssertEqual(try WatchContractCoding.decoder.decode(WatchSessionModel.self, from: data), model)
    }

    // MARK: #3494: the item target, the now-playing board and the transport command

    func testTheItemTargetTravelsInTheMetadataAndTheJSON() throws {
        var aimed = transfer("m1")
        aimed.itemTarget = WatchItemTarget(itemId: "ep-1", positionMs: 61_000)
        XCTAssertEqual(WatchMarginTransfer(metadata: aimed.metadata), aimed)
        XCTAssertTrue(PropertyListSerialization.propertyList(aimed.metadata, isValidFor: .binary))
        XCTAssertEqual(try JSONDecoder().decode(WatchMarginTransfer.self, from: JSONEncoder().encode(aimed)), aimed)
        aimed.itemTarget = WatchItemTarget(itemId: "ep-1")
        XCTAssertEqual(WatchMarginTransfer(metadata: aimed.metadata)?.itemTarget, WatchItemTarget(itemId: "ep-1", positionMs: nil))
    }

    func testAMarginWithoutATargetCarriesNoTargetKeys() {
        let keys = Set(transfer("m1").metadata.keys)
        XCTAssertFalse(keys.contains(WatchMarginTransfer.Key.targetItemId))
        XCTAssertFalse(keys.contains(WatchMarginTransfer.Key.targetPositionMs))
        XCTAssertNil(WatchMarginTransfer(metadata: transfer("m1").metadata)?.itemTarget)
    }

    func testABlankOrNegativeTargetReadsAsNoTargetOrNoPosition() throws {
        var metadata = transfer("m1").metadata
        metadata[WatchMarginTransfer.Key.targetItemId] = "   "
        XCTAssertNil(WatchMarginTransfer(metadata: metadata)?.itemTarget)
        metadata[WatchMarginTransfer.Key.targetItemId] = "ep"
        metadata[WatchMarginTransfer.Key.targetPositionMs] = -5
        XCTAssertEqual(WatchMarginTransfer(metadata: metadata)?.itemTarget, WatchItemTarget(itemId: "ep"))
    }

    func testABoardFromTheBuildBeforeNowPlayingStillDecodesAndANewOneKeepsIt() throws {
        let old = #"{"endNotes":{},"phoneTime":1800000000}"#
        let board = try WatchContractCoding.decoder.decode(WatchBoard.self, from: Data(old.utf8))
        XCTAssertNil(board.nowPlaying)
        let playing = WatchNowPlaying(itemId: "ep", title: "An episode", isPlaying: true, positionMs: 5_000, positionAt: t0, rate: 1.5)
        let new = WatchBoard(phoneTime: t0, nowPlaying: playing)
        XCTAssertEqual(WatchBoard(context: [WatchContract.boardKey: try XCTUnwrap(new.encoded)])?.nowPlaying, playing)
    }

    func testNowPlayingMovesOnWhilePlayingAndStandsStillWhenPaused() {
        let playing = WatchNowPlaying(itemId: "ep", title: "t", isPlaying: true, positionMs: 10_000, positionAt: t0, rate: 2)
        XCTAssertEqual(playing.position(at: t0.addingTimeInterval(5)), 20_000)
        XCTAssertEqual(playing.position(at: t0.addingTimeInterval(-5)), 10_000, "never before it was read")
        var paused = playing
        paused.isPlaying = false
        XCTAssertEqual(paused.position(at: t0.addingTimeInterval(500)), 10_000)
        var huge = playing
        huge.positionMs = Int.max - 1
        XCTAssertEqual(huge.position(at: t0.addingTimeInterval(500)), Int.max)
    }

    func testEveryTransportCommandRoundTripsAndOnlyAFreshOneRuns() throws {
        for command in WatchTransport.allCases {
            let envelope = WatchEnvelope(seq: 1, sentAt: t0, clock: nil, message: .transport(command))
            XCTAssertTrue(PropertyListSerialization.propertyList(envelope.dictionary, isValidFor: .binary))
            XCTAssertEqual(WatchEnvelope(dictionary: envelope.dictionary)?.message, .transport(command))
        }
        let sent = WatchEnvelope(seq: 1, sentAt: t0, clock: nil, message: .transport(.skipForward))
        XCTAssertTrue(sent.transportIsFresh(now: t0.addingTimeInterval(9)))
        XCTAssertFalse(sent.transportIsFresh(now: t0.addingTimeInterval(11)), "a skip that arrives late is dropped")
        XCTAssertFalse(sent.transportIsFresh(now: t0.addingTimeInterval(-30)), "a time far in the future is not trusted")
        // A Watch two minutes ahead of the phone: its clock says 120 s later than the phone's.
        let ahead = WatchEnvelope(seq: 1, sentAt: t0.addingTimeInterval(120), clock: WatchClockStamp(offset: 120, measuredAt: t0), message: .transport(.pause))
        XCTAssertTrue(ahead.transportIsFresh(now: t0.addingTimeInterval(3)))
        XCTAssertFalse(ahead.transportIsFresh(now: t0.addingTimeInterval(30)))
    }

    func testAnUnknownTransportCommandFromALaterBuildDoesNotDecode() {
        let json = #"{"v":3,"seq":1,"sentAt":1800000000,"message":{"transport":{"_0":"seekToChapter"}}}"#
        XCTAssertNil(try? WatchContractCoding.decoder.decode(WatchEnvelope.self, from: Data(json.utf8)))
    }
}
