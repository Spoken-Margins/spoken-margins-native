import Foundation
import XCTest
@testable import SessionKit

/// The Watch keeps its only copy of a spoken Margin until the phone confirms it. `WatchContractTests` and
/// `WatchRefusedRetryTests` check each rule of that on its own; here the real ledger and the real recordings folder
/// are driven through long drawn sequences of the same steps (answers twice, late, for other bytes; the app ended
/// between any two steps and launched again), with the invariant checked after every step. A second test hands the
/// phone's real file worker recordings newest first.
final class WatchHandoffFuzzTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "watch-handoff-fuzz-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func sha(_ text: String) throws -> String {
        let url = root.appending(path: "sha-input")
        try Data(text.utf8).write(to: url)
        return try WatchMarginFolderStore<WatchMarginInbox.Entry>.digest(of: url).sha256
    }

    /// A model of the Watch app with `WatchLink`'s own order of steps: the ledger is saved before a recording's file
    /// is removed, and a launch adopts recordings the saved ledger does not know. `saved` is the ledger on the
    /// Watch's disk, `ledger` the one the running app holds; ending the app throws `ledger` away.
    ///
    /// After every step: a recording's file is gone only if the ledger let go of it on an answer that says filed for
    /// its own bytes, or the listener deleted it. After every launch: each recording still owed is held again.
    func testTheWatchNeverLetsGoOfARecordingThePhoneDidNotConfirm() throws {
        for seed in 1...100 {
            var random = SeededRandom(seed: UInt64(seed))
            let folder = root.appending(path: "watch-\(seed)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var saved = WatchMarginLedger()
            var ledger = saved
            var confirmed: Set<String> = []
            var deletedByListener: Set<String> = []
            var made: [String: String] = [:] // id -> sha256 of its recording
            var now = t0

            func file(_ id: String) -> URL { folder.appending(path: "\(id).m4a") }
            func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

            for step in 0..<50 {
                let note = "seed \(seed) step \(step)"
                now = now.addingTimeInterval(Double(Int.random(in: 1...900, using: &random)))
                switch Int.random(in: 0..<9, using: &random) {
                case 0, 1: // a recording stops; the app may end before the ledger is saved
                    let id = "m\(seed)-\(step)"
                    try Data("audio-\(id)".utf8).write(to: file(id))
                    made[id] = try sha("audio-\(id)")
                    if Bool.random(using: &random) {
                        ledger.record(
                            WatchMarginTransfer(id: id, wallStart: now, durationMs: 1_000, sha256: made[id]!),
                            fileName: "\(id).m4a", now: now)
                        saved = ledger
                    }
                case 2: // handed to WatchConnectivity
                    for (id, _) in WatchRecordingFolder.sendable(ledger.due(now: now, inFlight: []), in: ledger, directory: folder) {
                        _ = ledger.markSent(id, now: now)
                    }
                    saved = ledger
                case 3, 4: // an answer arrives, once or twice: any id, right or wrong bytes, any outcome
                    guard let id = made.keys.sorted().randomElement(using: &random) else { continue }
                    let rightBytes = Int.random(in: 0..<4, using: &random) != 0
                    let outcome: WatchMarginAnswer.Outcome = [.filed, .alreadyFiled, .rejected].randomElement(using: &random)!
                    let status: WatchMarginReceipt.Status = [.stored, .duplicate, .checksumMismatch, .incomplete].randomElement(using: &random)!
                    let answer = WatchMarginAnswer(
                        receipt: WatchMarginReceipt(captureId: id, sha256: rightBytes ? made[id]! : "beef", status: status),
                        outcome: outcome, sessionId: Bool.random(using: &random) ? "live-1" : nil, filedIn: "Lecture")
                    for _ in 0..<Int.random(in: 1...2, using: &random) {
                        let heldBefore = ledger.held(id) != nil
                        if case .filed(let name) = ledger.apply(answer, now: now) {
                            XCTAssertTrue(heldBefore, "\(note): let go of \(id), which it did not hold")
                            XCTAssertTrue(answer.confirmsFiled && rightBytes, "\(note): let go of \(id) on \(answer)")
                            confirmed.insert(id)
                            saved = ledger // the ledger is saved first; the app may end before the file is removed
                            if Bool.random(using: &random) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
                        }
                    }
                    saved = ledger
                case 5: // the listener deletes a waiting one
                    guard let id = ledger.holdingIds.sorted().randomElement(using: &random) else { continue }
                    if let name = ledger.delete(id) {
                        deletedByListener.insert(id)
                        saved = ledger
                        if Bool.random(using: &random) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
                    }
                case 6: // Retry
                    if let id = ledger.holdingIds.sorted().randomElement(using: &random) {
                        ledger.retry(id)
                        saved = ledger
                    }
                case 7: // a transfer fails, and a hello goes unanswered
                    if let id = ledger.holdingIds.sorted().randomElement(using: &random) {
                        ledger.transferFailed(id, error: "x", now: now)
                    }
                    ledger.unansweredAfterHello(answered: [], inFlight: [], now: now)
                    saved = ledger
                default: // the app is ended and launched again
                    ledger = try JSONDecoder().decode(WatchMarginLedger.self, from: JSONEncoder().encode(saved))
                    let orphans = WatchRecordingFolder.orphanCandidates(in: folder, excluding: ledger.recordingFileNames).map {
                        WatchRecordingFolder.Orphan(
                            url: $0, createdAt: now, duration: 1, sha256: made[$0.deletingPathExtension().lastPathComponent] ?? "")
                    }
                    let spare = WatchRecordingFolder.spare(orphans, in: ledger)
                    WatchRecordingFolder.adopt(orphans, into: &ledger, now: now)
                    saved = ledger
                    for name in spare { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
                    for id in made.keys.sorted() where !confirmed.contains(id) && !deletedByListener.contains(id) {
                        XCTAssertNotNil(ledger.held(id), "\(note): after a launch \(id) is owed to the phone but not held")
                    }
                }
                XCTAssertEqual(Set(ledger.holdingIds).count, ledger.holdingIds.count, "\(note): an id is held twice")
                for id in made.keys.sorted() where !exists(id) {
                    XCTAssertTrue(
                        confirmed.contains(id) || deletedByListener.contains(id),
                        "\(note): \(id)'s recording is gone and the phone never confirmed it")
                }
            }
        }
    }

    /// Recordings reach the phone in any order (a short one overtakes a long one; a Retry arrives a day late). With
    /// no session to join they share one quick session, whose Margins are listed in the order they were spoken,
    /// whatever their ids sort as.
    func testRecordingsArrivingNewestFirstAreListedInTheOrderTheyWereSpoken() async throws {
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        func spoken(_ id: String, at offset: TimeInterval) throws -> WatchMarginTransfer {
            WatchMarginTransfer(id: id, wallStart: t0.addingTimeInterval(offset), durationMs: 2_000, sha256: try sha("audio-\(id)"))
        }
        func deliver(_ transfer: WatchMarginTransfer) throws {
            let received = root.appending(path: "received-\(transfer.id).m4a")
            try Data("audio-\(transfer.id)".utf8).write(to: received)
            try worker.storeIncoming(fileAt: received, transfer: transfer)
        }
        let early = try spoken("a-early", at: 100), middle = try spoken("z-middle", at: 160), late = try spoken("m-late", at: 220)
        for margin in [late, early] {
            try deliver(margin)
            let pass = await worker.fileWatchInbox(now: t0.addingTimeInterval(1_000))
            XCTAssertEqual(pass.answers.map(\.outcome), [.filed])
        }
        try deliver(middle)
        let pass = await worker.fileWatchInbox(now: t0.addingTimeInterval(1_100))
        XCTAssertEqual(pass.answers.map(\.outcome), [.filed])

        let sessions = await worker.allSessions()
        XCTAssertEqual(sessions.count, 1, "one quick session")
        XCTAssertEqual(sessions.first?.margins.map(\.id), [early, middle, late].map(\.marginId))
        let relaunched = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        let afterRelaunch = await relaunched.allSessions()
        XCTAssertEqual(afterRelaunch.first?.margins.map(\.id), [early, middle, late].map(\.marginId), "and the saved file keeps that order")
    }
}
