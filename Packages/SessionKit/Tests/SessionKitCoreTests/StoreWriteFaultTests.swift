import Foundation
import SQLite3
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// What the SQLite store does with a Margin when a write cannot happen, on real database files: a database that
/// cannot grow (the stand-in for a full phone), another connection holding the write lock, and a file that is not a
/// database. Each failure must reach the caller as an error and leave nothing half written. Two more checks cover
/// writes that do happen: deleting one item takes only that item's Margins even when other item ids look like it,
/// and every way a stored Margin is rewritten keeps every Margin, its fields and its order.
final class StoreWriteFaultTests: XCTestCase {
    private var root: URL!
    private var path: String { root.appendingPathComponent("library.sqlite").path }
    private var store: SQLiteSessionStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("store-write-fault-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: path)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func exec(_ sql: String, file: StaticString = #filePath, line: UInt = #line) {
        var message: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(store.db, sql, nil, nil, &message)
        XCTAssertEqual(code, SQLITE_OK, message.map { String(cString: $0) } ?? "", file: file, line: line)
        sqlite3_free(message)
    }

    private func pageCount() -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(store.db, "PRAGMA page_count;", -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : 0
    }

    /// The database may not grow past its present size plus `slack` pages, so a big new payload gets SQLITE_FULL
    /// while small rows still fit.
    private func stopTheDatabaseGrowing(slack: Int = 0) {
        exec("PRAGMA wal_checkpoint(TRUNCATE);")
        exec("PRAGMA max_page_count = \(pageCount() + slack);")
    }

    private func letTheDatabaseGrow() { exec("PRAGMA max_page_count = 1073741823;") }

    private func margin(
        _ id: String, session: String = "session-1", item: String = "item-1",
        createdAt: Date = Date(timeIntervalSince1970: 1_780_000_000), text: String = "Words.", audioPath: String? = nil
    ) -> Interjection {
        Interjection(
            id: id, itemId: item, sessionId: session, targetType: .item, targetId: item,
            createdAt: createdAt, roughPercent: 10,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: nil),
            audioPath: audioPath, audioStatus: audioPath == nil ? "discarded" : "saved", transcriptionStatus: "transcribed",
            transcript: text, cleanedTranscript: nil, displayText: text, status: "active",
            captureKind: audioPath == nil ? .written : .audio)
    }

    private func item(_ id: String) -> Item {
        Item(id: id, title: "Notes \(id)", mediaType: "text", text: "First line.\n\nSecond line.", externalReference: nil,
             status: "needs_listening_map", externalReferenceType: "manual", createdAt: Date(timeIntervalSince1970: 1))
    }

    private func session(_ id: String, item: String) -> Session {
        let made = Date(timeIntervalSince1970: 1_780_000_000)
        return Session(
            id: id, itemId: item, createdAt: made, updatedAt: made, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: item, position: Position(charOffset: 0),
            completionPercent: 0, playbackRate: 1)
    }

    // MARK: A database that cannot grow

    /// The error carries SQLite's code 13 after the step's name, which is what `WatchStoreRefusal` reads to tell the
    /// Watch "iPhone full". The failed save leaves no row and does not use up the next Margin number.
    func testASaveIntoAFullDatabaseThrowsTheFullCodeAndLeavesNoRowAndNoUsedNumber() throws {
        try store.seed(item: item("item-1"))
        try store.saveSession(session("session-1", item: "item-1"))
        let kept = try store.saveNewInterjection(margin("unset", text: "kept"))
        XCTAssertEqual(kept.id, "ij-001")
        let big = margin("unset", text: String(repeating: "x", count: 400_000))

        stopTheDatabaseGrowing()
        XCTAssertThrowsError(try store.saveNewInterjection(big)) { error in
            XCTAssertTrue("\(error)".contains("step_insert_new_margin:13"), "SQLITE_FULL is 13: \(error)")
        }
        var named = big
        named.id = "ij-007"
        XCTAssertThrowsError(try store.saveInterjection(named)) { error in
            XCTAssertTrue("\(error)".contains("step_save:13"), "SQLITE_FULL is 13: \(error)")
        }
        XCTAssertEqual(try store.loadInterjections(sessionId: "session-1"), [kept], "the Margin saved before is as it was")

        letTheDatabaseGrow()
        let later = try store.saveNewInterjection(big)
        XCTAssertEqual(later.id, "ij-002", "the failed save took no number")
        XCTAssertEqual(try SQLiteSessionStore(path: path).loadInterjections(sessionId: "session-1").map(\.id), ["ij-001", "ij-002"])
    }

    /// A friend's packet is one layer and its Margins. When the last Margin does not fit, the layer and the Margins
    /// that did fit are rolled back, so the same packet can be imported again whole.
    func testAnImportThatRunsOutOfRoomLeavesNoLayerAndNoMarginsAndCanBeRunAgain() throws {
        try store.seed(item: item("item-1"))
        let layer = ImportedCommentaryLayer(
            id: "ana", itemId: "item-1", packageDigest: "d", packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode", durationMs: 1_000),
            displayLabel: "Ana", importedAt: Date(timeIntervalSince1970: 1), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false)
        let records = (0..<6).map { index in
            ImportedCommentaryInterjection(
                id: "m\(index)", layerId: "ana", packageScopedId: "m\(index)", createdAt: Date(timeIntervalSince1970: 1),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: String(repeating: "w", count: index == 5 ? 400_000 : 10),
                audioPath: "ImportedCommentary/m\(index).m4a", audioDurationMs: 4_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: index * 1_000, confidence: 1))
        }

        stopTheDatabaseGrowing(slack: 3)
        XCTAssertThrowsError(try store.importCommentaryLayer(layer, interjections: records))
        XCTAssertNil(try store.loadImportedCommentaryLayer(id: "ana"), "the layer must not stay without its Margins")
        XCTAssertEqual(try store.loadImportedCommentaryInterjections(layerId: "ana").count, 0, "nor some of its Margins without the rest")
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: "item-1").count, 0)

        letTheDatabaseGrow()
        _ = try store.importCommentaryLayer(layer, interjections: records)
        XCTAssertEqual(try store.loadImportedCommentaryInterjections(layerId: "ana").map(\.id).sorted(), records.map(\.id))
    }

    // MARK: Another writer holds the lock

    /// The lock is held by a second connection for the whole of both saves, so they fail on state, not on timing; the
    /// short busy timeout only keeps the test quick. Nothing is stored, and no Margin number is used up.
    func testASaveWhileAnotherConnectionHoldsTheWriteLockThrowsBusyAndTakesNoNumber() throws {
        try store.seed(item: item("item-1"))
        try store.saveSession(session("session-1", item: "item-1"))
        var other: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &other, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(other) }
        XCTAssertEqual(sqlite3_exec(other, "BEGIN IMMEDIATE;", nil, nil, nil), SQLITE_OK)
        sqlite3_busy_timeout(store.db, 20)

        XCTAssertThrowsError(try store.saveNewInterjection(margin("unset", text: "while locked")))
        XCTAssertThrowsError(try store.saveInterjection(margin("ij-009", text: "while locked"))) { error in
            XCTAssertTrue("\(error)".contains("step_save:5"), "SQLITE_BUSY is 5: \(error)")
        }

        XCTAssertEqual(sqlite3_exec(other, "COMMIT;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try store.loadInterjections(sessionId: "session-1"), [], "neither failed save left a row")
        let saved = try store.saveNewInterjection(margin("unset", text: "after the lock"))
        XCTAssertEqual(saved.id, "ij-001", "the failed save took no number")
        XCTAssertEqual(try store.loadInterjections(sessionId: "session-1").compactMap(\.displayText), ["after the lock"])
    }

    // MARK: A file that is not a database

    /// Opening must fail and leave the file's bytes alone: a Library that is damaged is never replaced by an empty one.
    func testAFileThatIsNotADatabaseRefusesToOpenAndIsLeftAsItIs() throws {
        store = nil
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        let scribble = Data(repeating: 0x5A, count: 8_192)
        try scribble.write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try SQLiteSessionStore(path: path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), scribble)
    }

    // MARK: Deleting one item

    /// Item ids that are prefixes of each other, differ only by case, a trailing space or an accent's form, or hold
    /// the characters SQL's LIKE treats as wildcards (`%`, `_`). Every item has two sessions whose Margins are both
    /// numbered from `ij-001`, and one row in quarantine. Deleting the items one by one, in an order drawn from a
    /// fixed seed, takes exactly the deleted item's rows each time.
    func testDeletingAnItemLeavesItemsWithLookalikeIdsAlone() throws {
        let ids = ["item", "item-1", "item-10", "item_1", "item%", "item#v2", "ITEM-1", "item-1 ", "ite\u{301}m"]
        for id in ids {
            try store.seed(item: item(id))
            for pass in ["a", "b"] {
                let sessionId = "session-\(id)-\(pass)"
                try store.saveSession(session(sessionId, item: id))
                for number in 1...3 {
                    try store.saveInterjection(margin(String(format: "ij-%03d", number), session: sessionId, item: id, text: "\(id)/\(pass)/\(number)"))
                }
            }
        }
        // One Margin per item that cannot be decoded; reading the item moves it to quarantine.
        exec("UPDATE records SET payload = json_set(payload, '$.createdAt', 12) WHERE kind = 'interjection' AND id LIKE '%-a::ij-003';")
        for id in ids { XCTAssertEqual(try store.loadInterjections(itemId: id).count, 5, id.debugDescription) }
        XCTAssertEqual(try store.quarantinedRecordCount(), ids.count)

        let seed: UInt64 = 7
        var random = SeededRandom(seed: seed)
        var remaining = ids
        for id in ids.shuffled(using: &random) {
            let note = "seed \(seed): after deleting \(id.debugDescription)"
            try store.deleteItem(id: id)
            remaining.removeAll { $0 == id }
            XCTAssertEqual(try store.loadInterjections(itemId: id), [], note)
            for other in remaining {
                XCTAssertEqual(
                    try store.loadInterjections(itemId: other).compactMap(\.displayText).sorted(),
                    ["a/1", "a/2", "b/1", "b/2", "b/3"].map { "\(other)/\($0)" }, "\(note), \(other.debugDescription) lost or gained a Margin")
                XCTAssertEqual(try store.loadSessions(itemId: other).count, 2, "\(note), \(other.debugDescription)")
            }
            XCTAssertEqual(try store.quarantinedRecordCount(), remaining.count, note)
        }
    }

    // MARK: Rewrites

    /// A stored Margin is one JSON payload, and every change decodes it, changes it and writes the whole of it back.
    /// From a fixed seed: Margins with awkward words (quotes, backslashes, a NUL, emoji, SQL comment marks) are saved,
    /// then starred, linked as replies and saved whole in a drawn order, a launch pass runs, and the file is opened
    /// again. Every Margin is still there once, oldest first, with its words, recording, place, star and reply link.
    func testEveryWayAMarginIsRewrittenKeepsEveryMarginItsFieldsAndItsOrder() throws {
        let seed: UInt64 = 20_270_102
        var random = SeededRandom(seed: seed)
        try store.seed(item: item("item-1"))
        let alphabet = Array("abc XYZ é 日本 🎧 \" \\ \n \u{0} ' % _ :: ; -- \u{202E}")
        let link = MarginReplyLink(conversationId: "c", parentPackageDigest: "d", parentPackageScopedId: "p")
        for round in 0..<8 {
            let note = "seed \(seed) round \(round)"
            let sessionId = "session-\(round)"
            try store.saveSession(session(sessionId, item: "item-1"))
            var expected: [String: Interjection] = [:]
            // Each Margin in its own whole second: dates are stored to the second.
            for second in Array(0..<200).shuffled(using: &random).prefix(12) {
                let text = String((0..<Int.random(in: 0...40, using: &random)).map { _ in alphabet.randomElement(using: &random)! })
                let audio: String? = Bool.random(using: &random) ? "SpokenMargins/interjections/\(round)-\(second).m4a" : nil
                let saved = try store.saveNewInterjection(margin(
                    "unset", session: sessionId, createdAt: Date(timeIntervalSince1970: 1_780_000_000 + Double(second)),
                    text: text, audioPath: audio))
                XCTAssertNil(expected[saved.id], "\(note): the number \(saved.id) was given out twice")
                expected[saved.id] = saved
            }
            for id in expected.keys.sorted().shuffled(using: &random) {
                switch Int.random(in: 0..<4, using: &random) {
                case 0:
                    expected[id] = try store.updateInterjection(id: id, sessionId: sessionId) { $0.isStarredForSharing = true }
                case 1:
                    _ = try store.updateReply(ofInterjection: id, sessionId: sessionId, to: link)
                    expected[id]?.replyTo = link
                case 2:
                    try store.saveInterjection(try XCTUnwrap(expected[id]))
                default:
                    break
                }
            }
            _ = try store.settleOrphanedTranscriptions()
            let reopened = try SQLiteSessionStore(path: path)
            let loaded = try reopened.loadInterjections(sessionId: sessionId)
            XCTAssertEqual(loaded.map(\.id), expected.values.sorted { $0.createdAt < $1.createdAt }.map(\.id), "\(note): every Margin once, oldest first")
            for margin in loaded {
                let want = expected[margin.id]
                XCTAssertEqual(margin.transcript, want?.transcript, "\(note) \(margin.id) words")
                XCTAssertEqual(margin.displayText, want?.displayText, "\(note) \(margin.id) shown words")
                XCTAssertEqual(margin.audioPath, want?.audioPath, "\(note) \(margin.id) recording")
                XCTAssertEqual(margin.createdAt, want?.createdAt, "\(note) \(margin.id) date")
                XCTAssertEqual(margin.anchor, want?.anchor, "\(note) \(margin.id) place")
                XCTAssertEqual(margin.isStarredForSharing, want?.isStarredForSharing, "\(note) \(margin.id) star")
                XCTAssertEqual(margin.replyTo, want?.replyTo, "\(note) \(margin.id) reply link")
            }
            XCTAssertEqual(
                try reopened.loadInterjections(itemId: "item-1").filter { $0.sessionId == sessionId }.map(\.id), loaded.map(\.id),
                "\(note): the item's list agrees with the session's")
        }
        XCTAssertEqual(try store.quarantinedRecordCount(), 0, "seed \(seed): no rewrite left a row that cannot be read")
    }
}
