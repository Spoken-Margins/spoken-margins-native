import Foundation
import SessionKit
import XCTest

/// The Watch's saved state survives a later build's field changes (#6549). `current-build.json` is a state file as this
/// build writes it, with held Margins in every status, filed records, deleted ids and a model with every part set. A
/// later build must still read it whole: a test here that fails after a change to the Watch's saved types means
/// Watches upgrading to that build would lose part of their state.
final class WatchLinkStateFileTests: XCTestCase {
    private static let fixtureURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/watch-state/current-build.json")

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("watch-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: The state the fixture holds

    private static let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    static func fullState() -> WatchLinkState {
        var ledger = WatchMarginLedger()
        let clock = WatchClockStamp(offset: 1.25, measuredAt: t0)
        let transfers = [
            WatchMarginTransfer(id: "m-saved", wallStart: t0, durationMs: 4_000, sessionId: "s-watch", clock: clock, sha256: "aa"),
            WatchMarginTransfer(id: "m-sent", wallStart: t0.addingTimeInterval(10), durationMs: 5_000, sha256: "bb"),
            WatchMarginTransfer(
                id: "m-refused", wallStart: t0.addingTimeInterval(20), durationMs: 6_000, sha256: "cc",
                itemTarget: WatchItemTarget(itemId: "item-1", positionMs: 61_000, mediaFile: "episode.mp3")
            ),
            WatchMarginTransfer(id: "m-filed", wallStart: t0.addingTimeInterval(30), durationMs: 7_000, sha256: "dd"),
            WatchMarginTransfer(id: "m-deleted", wallStart: t0.addingTimeInterval(40), durationMs: 8_000, sha256: "ee"),
        ]
        for transfer in transfers {
            ledger.record(transfer, fileName: "\(transfer.id).m4a", now: transfer.wallStart.addingTimeInterval(1))
        }
        _ = ledger.markSent("m-sent", now: t0.addingTimeInterval(50))
        _ = ledger.markSent("m-refused", now: t0.addingTimeInterval(50))
        _ = ledger.apply(
            WatchMarginAnswer(
                receipt: WatchMarginReceipt(captureId: "m-refused", sha256: "cc", status: .stored), outcome: .rejected,
                reason: WatchMarginAnswer.deletedOrMovedWords
            ),
            now: t0.addingTimeInterval(60)
        )
        _ = ledger.markSent("m-filed", now: t0.addingTimeInterval(50))
        _ = ledger.apply(
            WatchMarginAnswer(
                receipt: WatchMarginReceipt(captureId: "m-filed", sha256: "dd", status: .stored), outcome: .filed, sessionId: "s-phone",
                filedIn: "Budget meeting", positionMs: 70_000
            ),
            now: t0.addingTimeInterval(70)
        )
        _ = ledger.delete("m-deleted")

        var model = WatchSessionModel()
        model.clock = clock
        model.apply(
            WatchBoard(
                running: WatchSessionInfo(id: "s-phone", kind: .meeting, title: "Budget meeting", owner: .phone, startedAt: t0, startPositionMs: 0),
                endNotes: ["s-old": "Lecture ended at 10:20, when you started Meeting on iPhone"],
                phoneTime: t0.addingTimeInterval(80),
                nowPlaying: WatchNowPlaying(
                    itemId: "item-1", title: "An episode", isPlaying: true, positionMs: 61_000, positionAt: t0.addingTimeInterval(80),
                    rate: 1.5, mediaFile: "episode.mp3"
                )
            ),
            receivedAt: t0.addingTimeInterval(81)
        )
        _ = model.start(kind: .paper, id: "s-watch-ended", now: t0.addingTimeInterval(90))
        _ = model.end(now: t0.addingTimeInterval(120), stoppedAt: t0.addingTimeInterval(110))
        _ = model.start(kind: .audiobook, id: "s-watch", now: t0.addingTimeInterval(130))
        return WatchLinkState(ledger: ledger, model: model, seq: 42)
    }

    private func write(_ data: Data) throws -> URL {
        let url = directory.appendingPathComponent("WatchLinkState.json")
        try data.write(to: url)
        return url
    }

    private func fixtureObject() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixtureURL)) as? [String: Any])
    }

    private func read(_ object: [String: Any]) throws -> WatchLinkStateFile.Read {
        WatchLinkStateFile.read(try write(JSONSerialization.data(withJSONObject: object)), now: Self.t0)
    }

    // MARK: The current build's file

    func testFixtureIsWhatThisBuildWrites() throws {
        if ProcessInfo.processInfo.environment["WRITE_WATCH_STATE_FIXTURE"] == "1" {
            let encoder = WatchContractCoding.encoder
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try encoder.encode(Self.fullState()).write(to: Self.fixtureURL)
        }
        let read = WatchLinkStateFile.read(Self.fixtureURL)
        XCTAssertEqual(read.lost, [])
        XCTAssertNil(read.keptAside)
        XCTAssertEqual(read.state, Self.fullState())
    }

    func testFixtureCoversEveryPart() throws {
        let object = try fixtureObject()
        let ledger = try XCTUnwrap(object["ledger"] as? [String: Any])
        let model = try XCTUnwrap(object["model"] as? [String: Any])
        XCTAssertEqual(Set(ledger.keys), ["held", "filed", "deleted"])
        XCTAssertEqual(Set(model.keys), ["board", "boardReceivedAt", "local", "endedHere", "clock"])
        XCTAssertEqual((ledger["held"] as? [Any])?.count, 3)
        XCTAssertEqual((ledger["filed"] as? [Any])?.count, 1)
        XCTAssertEqual(ledger["deleted"] as? [String], ["m-deleted"])
    }

    // MARK: A later build's changes

    /// A field a later build writes and this one doesn't know: ignored, nothing lost.
    func testAddedFieldsInEveryPartAreIgnored() throws {
        var object = try fixtureObject()
        object["newTopLevel"] = 1
        var ledger = try XCTUnwrap(object["ledger"] as? [String: Any])
        var held = try XCTUnwrap(ledger["held"] as? [[String: Any]])
        held[0]["newRowField"] = ["x": 1]
        ledger["held"] = held
        ledger["newLedgerField"] = true
        object["ledger"] = ledger
        var model = try XCTUnwrap(object["model"] as? [String: Any])
        var board = try XCTUnwrap(model["board"] as? [String: Any])
        board["newBoardField"] = "x"
        model["board"] = board
        model["newModelField"] = 3
        object["model"] = model

        let read = try read(object)
        XCTAssertEqual(read.lost, [])
        XCTAssertEqual(read.state, Self.fullState())
    }

    /// A field this build reads but the file lacks, as when a later build makes a field required that earlier builds
    /// never wrote. Each row loses at most its own part; the ledger always survives.
    func testMissingFieldsCostOnlyTheirOwnPart() throws {
        let full = Self.fullState()
        struct Row {
            var name: String
            var edit: (inout [String: Any]) -> Void
            var lost: [String]
            var check: (WatchLinkState) -> Void
        }
        func editModel(_ object: inout [String: Any], _ body: (inout [String: Any]) -> Void) {
            var model = object["model"] as! [String: Any]
            body(&model)
            object["model"] = model
        }
        let rows: [Row] = [
            Row(name: "model.endedHere missing", edit: { editModel(&$0) { $0["endedHere"] = nil } }, lost: []) { state in
                XCTAssertTrue(state.model.endedHere.isEmpty)
                XCTAssertEqual(state.model.board, full.model.board)
            },
            Row(name: "board.endNotes missing", edit: { editModel(&$0) { model in
                var board = model["board"] as! [String: Any]
                board["endNotes"] = nil
                model["board"] = board
            } }, lost: []) { state in
                XCTAssertEqual(state.model.board?.endNotes, [:])
                XCTAssertEqual(state.model.board?.running, full.model.board?.running)
            },
            Row(name: "board.phoneTime missing", edit: { editModel(&$0) { model in
                var board = model["board"] as! [String: Any]
                board["phoneTime"] = nil
                model["board"] = board
            } }, lost: ["model.board"]) { state in
                XCTAssertNil(state.model.board)
                XCTAssertEqual(state.model.local, full.model.local)
            },
            Row(name: "model.local wrong type", edit: { editModel(&$0) { $0["local"] = "unexpected" } }, lost: ["model.local"]) { state in
                XCTAssertNil(state.model.local)
                XCTAssertEqual(state.model.endedHere, full.model.endedHere)
            },
            Row(name: "seq missing", edit: { $0["seq"] = nil }, lost: []) { state in
                XCTAssertEqual(state.seq, 0)
            },
            Row(name: "model wrong type", edit: { $0["model"] = [1, 2] }, lost: ["model"]) { state in
                XCTAssertEqual(state.model, WatchSessionModel())
            },
            Row(name: "one held row lacks savedAt", edit: { object in
                var ledger = object["ledger"] as! [String: Any]
                var held = ledger["held"] as! [[String: Any]]
                held[1]["savedAt"] = nil
                ledger["held"] = held
                object["ledger"] = ledger
            }, lost: ["ledger.held[1]"]) { state in
                XCTAssertEqual(state.ledger.holdingIds, [full.ledger.holdingIds[0], full.ledger.holdingIds[2]])
            },
            Row(name: "one deleted id is not a string", edit: { object in
                var ledger = object["ledger"] as! [String: Any]
                ledger["deleted"] = [7, "m-deleted"]
                object["ledger"] = ledger
            }, lost: ["ledger.deleted[0]"]) { _ in },
        ]
        for row in rows {
            var object = try fixtureObject()
            row.edit(&object)
            let read = try read(object)
            XCTAssertEqual(read.lost, row.lost, row.name)
            let state = try XCTUnwrap(read.state, row.name)
            // The ledger always survives: held recordings and the deleted list.
            if !row.lost.contains(where: { $0.hasPrefix("ledger") }) {
                XCTAssertEqual(state.ledger, full.ledger, row.name)
            }
            XCTAssertEqual(state.ledger.deleted, full.ledger.deleted, row.name)
            XCTAssertEqual(read.keptAside != nil, !row.lost.isEmpty, row.name)
            row.check(state)
        }
    }

    // MARK: Keeping the file aside

    func testUnreadableFileIsKeptAsideNotLost() throws {
        let bytes = Data("{\"ledger\": [not json".utf8)
        let url = try write(bytes)
        let read = WatchLinkStateFile.read(url, now: Self.t0)
        XCTAssertNil(read.state)
        XCTAssertEqual(read.lost, ["file"])
        let aside = try XCTUnwrap(read.keptAside)
        XCTAssertEqual(try Data(contentsOf: aside), bytes)
        XCTAssertEqual(try Data(contentsOf: url), bytes, "reading never changes the original")
    }

    func testPartLostKeepsTheWholeFileAside() throws {
        var object = try fixtureObject()
        object["model"] = "unexpected"
        let data = try JSONSerialization.data(withJSONObject: object)
        let url = try write(data)
        let read = WatchLinkStateFile.read(url, now: Self.t0)
        XCTAssertEqual(read.lost, ["model"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(read.keptAside)), data)
    }

    func testNoFileReadsAsNothingAndKeepsNothing() throws {
        let read = WatchLinkStateFile.read(directory.appendingPathComponent("WatchLinkState.json"))
        XCTAssertNil(read.state)
        XCTAssertEqual(read.lost, [])
        XCTAssertNil(read.keptAside)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testOnlyTheNewestCopiesAreKept() throws {
        let url = try write(Data("not json".utf8))
        for step in 0..<5 {
            _ = WatchLinkStateFile.read(url, now: Self.t0.addingTimeInterval(Double(step)))
        }
        let copies = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0 != "WatchLinkState.json" }.sorted()
        let first = Int(Self.t0.timeIntervalSince1970)
        XCTAssertEqual(copies, (2..<5).map { "WatchLinkState.unreadable-\(first + $0).json" })
    }

    // MARK: Writing

    func testWrittenStateReadsBackWhole() throws {
        let url = try write(WatchContractCoding.encoder.encode(Self.fullState()))
        let read = WatchLinkStateFile.read(url)
        XCTAssertEqual(read.lost, [])
        XCTAssertEqual(read.state, Self.fullState())
    }
}
