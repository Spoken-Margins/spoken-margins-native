import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// #1989 on a real SQLite store: sessions append to one book item, earlier Margins keep their places, a double End
/// writes once, and Resume takes only the last session's block and Margins back off.
final class OutsideBookWritesTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!
    private let utc = TimeZone(identifier: "UTC")!
    private let day1 = ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")!
    private let day2 = ISO8601DateFormatter().date(from: "2026-12-03T20:00:00Z")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func session(_ id: String, at start: Date, from startMs: Int, count: Int) -> LiveSession {
        var session = LiveSession(id: id, kind: .audiobook, startedAt: start, endedAt: start.addingTimeInterval(1_800), startPositionMs: startMs, endPositionMs: startMs + 1_800_000)
        session.bookItemId = "book"
        session.margins = (0..<count).map { session.margin(id: "\(id)-\($0)", text: "\(id) note \($0)", markedAt: start.addingTimeInterval(Double($0 + 1) * 60)) }
        return session
    }

    private func active() throws -> [Interjection] {
        try store.loadInterjections(itemId: "book").filter { $0.status == "active" }
    }

    func testSessionsAppendToOneBookAndEarlierMarginsKeepTheirPlaces() throws {
        let newBook = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .audiobook, title: "The Tide Clock", author: "Ines Harrow", createdAt: day1))
        let first = try LiveSessionWrites.appendToBook(session("s1", at: day1, from: 0, count: 3), bookItemId: "book", newBook: newBook, record: nil, timeZone: utc, in: store)
        XCTAssertEqual(first.linked.count, 3)
        let before = try active().sorted { $0.id < $1.id }
        XCTAssertEqual(before.count, 3)

        let second = try LiveSessionWrites.appendToBook(session("s2", at: day2, from: 1_800_000, count: 2), bookItemId: "book", newBook: nil, record: first.record, timeZone: utc, in: store)
        XCTAssertEqual(try store.listItems().filter { $0.id == "book" }.count, 1)
        let item = try store.loadItem(id: "book")
        XCTAssertTrue(item.text?.hasPrefix(first.item.text ?? "nil") ?? false)
        XCTAssertEqual(item.author, "Ines Harrow")
        let after = try active()
        XCTAssertEqual(after.count, 5)
        for margin in before {
            XCTAssertEqual(after.first { $0.id == margin.id }?.anchor.startChar, margin.anchor.startChar, "an earlier Margin moved")
        }
        let start = try XCTUnwrap(second.record.laterSessions?.first?.textStart)
        for (_, saved) in second.linked { XCTAssertGreaterThanOrEqual(saved.anchor.startChar, start) }

        // The same session ended twice (a burst, or End after a Resume whose take-off didn't run) is written once.
        let again = try LiveSessionWrites.appendToBook(session("s2", at: day2, from: 1_800_000, count: 2), bookItemId: "book", newBook: nil, record: second.record, timeZone: utc, in: store)
        XCTAssertEqual(try active().count, 5)
        XCTAssertEqual(again.item.text, item.text)
        XCTAssertEqual(again.record.laterSessions?.count, 1)

        // Resume takes the last block and its Margins back off, and nothing else.
        let notLast = try LiveSessionWrites.takeOffBook(sessionId: "s1", bookItemId: "book", record: again.record, in: store)
        XCTAssertNil(notLast.removedSession)
        let off = try LiveSessionWrites.takeOffBook(sessionId: "s2", bookItemId: "book", record: again.record, in: store)
        XCTAssertEqual(off.removedSession?.id, "s2")
        XCTAssertEqual(try store.loadItem(id: "book").text, first.item.text)
        XCTAssertEqual(Set(try active().map(\.id)), Set(before.map(\.id)))
    }

    func testTheMarginsTabSaysWhereInTheBookNeverAPercent() throws {
        let newBook = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .audiobook, title: "The Tide Clock", author: nil, createdAt: day1))
        let appended = try LiveSessionWrites.appendToBook(session("s1", at: day1, from: 0, count: 2), bookItemId: "book", newBook: newBook, record: nil, timeZone: utc, in: store)
        try appended.record.save(in: root)
        let entries = try MarginRowsReading.item("book", store: store, liveSessionDirectory: root)
        XCTAssertEqual(entries.privateRows.count, 2)
        let places = entries.privateRows.compactMap { $0.place?.outsidePlace }.sorted()
        XCTAssertEqual(places, ["about 1:00", "about 2:00"])
        for row in entries.privateRows {
            let line = MarginRowWording.placeLine(
                mediaTimeMs: row.interjection.anchor.mediaTimeMs, paragraph: row.place?.paragraph, roughPercent: row.interjection.roughPercent,
                outsidePlace: row.place?.outsidePlace, createdAt: row.interjection.createdAt, now: day1)
            XCTAssertTrue(line.hasPrefix("About "), line)
            XCTAssertFalse(line.contains("%"), line)
        }
        // A lost record (or a blank start): the day alone, still never a percent.
        LiveSessionRecord.remove(itemId: "book", from: root)
        for row in try MarginRowsReading.item("book", store: store, liveSessionDirectory: root).privateRows {
            XCTAssertEqual(row.place?.outsidePlace, "")
            let line = MarginRowWording.placeLine(
                mediaTimeMs: row.interjection.anchor.mediaTimeMs, paragraph: row.place?.paragraph, roughPercent: row.interjection.roughPercent,
                outsidePlace: row.place?.outsidePlace, createdAt: row.interjection.createdAt, now: day1)
            XCTAssertFalse(line.contains("%"), line)
            XCTAssertFalse(line.hasPrefix(" "), line)
        }
        // Without the records folder, the rows read as before.
        XCTAssertTrue(try MarginRowsReading.item("book", store: store).privateRows.allSatisfy { $0.place?.outsidePlace == nil })
    }

    func testEndingOnAFinishedBookUnfinishesIt() throws {
        var book = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .paper, title: "Middlemarch", author: nil, createdAt: day1))
        book.sourceCompletedAt = day1
        book.text = "Tue 1 Dec."
        try store.seed(item: book)
        let appended = try LiveSessionWrites.appendToBook(session("s1", at: day2, from: 0, count: 1), bookItemId: "book", newBook: nil, record: nil, timeZone: utc, in: store)
        XCTAssertNil(appended.item.sourceCompletedAt)
        XCTAssertNil(try store.loadItem(id: "book").sourceCompletedAt)
    }
    func testAnExistingBookIsNeverReplacedByTheNewBookAndADeletedOneStaysDeleted() throws {
        var book = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .paper, title: "Middlemarch", author: nil, createdAt: day1))
        book.text = "Earlier notes."
        try store.seed(item: book)
        let fresh = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .paper, title: "Middlemarch", author: nil, createdAt: day2))
        let appended = try LiveSessionWrites.appendToBook(session("s1", at: day2, from: 0, count: 1), bookItemId: "book", newBook: fresh, record: nil, timeZone: utc, in: store)
        XCTAssertTrue(appended.item.text?.hasPrefix("Earlier notes.\n\n") ?? false)
        var deleted = try store.loadItem(id: "book")
        deleted.deletedAt = day2
        try store.seed(item: deleted)
        let before = try store.loadItem(id: "book").text
        XCTAssertThrowsError(try LiveSessionWrites.appendToBook(session("s2", at: day2, from: 0, count: 1), bookItemId: "book", newBook: fresh, record: appended.record, timeZone: utc, in: store))
        XCTAssertEqual(try store.loadItem(id: "book").text, before)
    }
    func testAResumeNeverUndoesWhatTheListenerChangedOnTheBook() throws {
        let newBook = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .audiobook, title: "T", author: nil, createdAt: day1))
        var s1 = session("s1", at: day1, from: 0, count: 3)
        let first = try LiveSessionWrites.appendToBook(s1, bookItemId: "book", newBook: newBook, record: nil, timeZone: utc, in: store)
        let saved = first.linked.map(\.saved.id)
        // The listener edits one Margin's words and deletes another on the book page.
        try store.updateInterjection(id: saved[0], sessionId: first.linked[0].saved.sessionId, itemId: "book") { $0.displayText = "edited words" }
        try store.updateInterjection(id: saved[1], sessionId: first.linked[1].saved.sessionId, itemId: "book") { $0.status = "deleted" }
        let textBefore = try store.loadItem(id: "book").text
        // Resume: nothing comes off, so nothing the listener changed is lost.
        let off = try LiveSessionWrites.takeOffBook(sessionId: "s1", bookItemId: "book", record: first.record, in: store)
        XCTAssertNil(off.removedSession)
        XCTAssertEqual(try store.loadItem(id: "book").text, textBefore)
        // End again with one more Margin: the edit stays, the deleted one stays deleted, and nothing is doubled.
        s1.margins.append(s1.margin(id: "s1-3", text: "s1 note 3", markedAt: day1.addingTimeInterval(240)))
        let second = try LiveSessionWrites.appendToBook(s1, bookItemId: "book", newBook: nil, record: first.record, timeZone: utc, in: store)
        let active = try active()
        XCTAssertEqual(active.count, 3, active.map(\.id).description) // 0 (edited), 2 (re-created), 3 (new)
        XCTAssertEqual(active.first { $0.id == saved[0] }?.displayText, "edited words")
        XCTAssertEqual(try store.loadInterjections(itemId: "book").first { $0.id == saved[1] }?.status, "deleted")
        XCTAssertEqual(second.record.savedMarginIds?["s1-0"], saved[0])
        XCTAssertEqual(second.record.savedMarginIds?["s1-1"], saved[1])
    }

    /// #6435: Margin ids are numbered per session, so another session on the same book can hold a Margin with the
    /// same bare id as a live session's saved one. Resume and End take off, keep and label only the live session's own.
    func testAnotherSessionsMarginWithTheSameIdIsNeverTouched() throws {
        let newBook = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .audiobook, title: "T", author: nil, createdAt: day1))
        let s1 = session("s1", at: day1, from: 0, count: 2)
        let first = try LiveSessionWrites.appendToBook(s1, bookItemId: "book", newBook: newBook, record: nil, timeZone: utc, in: store)
        try first.record.save(in: root)
        let placerSession = LiveSessionMarginPlacer.sessionId(itemId: "book")
        XCTAssertTrue(first.linked.allSatisfy { $0.saved.sessionId == placerSession })
        // A second session on the book, holding Margins with the very same ids.
        var other = try XCTUnwrap(store.loadSessions().first { $0.id == placerSession })
        other.id = "session-book-other"
        try store.saveSession(other)
        for (_, saved) in first.linked {
            var copy = saved
            copy.sessionId = other.id
            copy.transcript = "another session's words"
            copy.cleanedTranscript = nil
            copy.displayText = "another session's words"
            try store.saveInterjection(copy)
        }
        func others() throws -> [Interjection] { try store.loadInterjections(sessionId: other.id) }
        XCTAssertEqual(try others().count, 2)

        // Labels: only the live session's own Margins get a book place.
        let rows = try MarginRowsReading.item("book", store: store, liveSessionDirectory: root).privateRows
        for row in rows {
            let place = row.place?.outsidePlace ?? ""
            if row.interjection.sessionId == other.id { XCTAssertEqual(place, "", row.interjection.id) } else { XCTAssertNotEqual(place, "") }
        }
        // Today's Margins dates only the live session's own Margins by their live moment.
        let madeAt = TodaysMarginsDigest.madeAt(records: [first.record])
        for margin in try others() { XCTAssertNil(madeAt[margin.sessionScopedId]) }
        XCTAssertEqual(madeAt.count, 2)
        // The export's current record keeps the other session's Margins as added later, never as the linked ones.
        let current = try XCTUnwrap(first.record.current(
            try store.loadInterjections(itemId: "book").compactMap(LiveSessionRecord.CurrentMargin.init)))
        XCTAssertEqual(current.session.margins.filter { $0.text == "another session's words" }.count, 2)
        XCTAssertEqual(current.session.margins.filter { $0.text.hasPrefix("s1 note") }.count, 2)

        // End again (a second End): the other session's Margins stay as they were.
        let again = try LiveSessionWrites.appendToBook(s1, bookItemId: "book", newBook: nil, record: first.record, timeZone: utc, in: store)
        XCTAssertTrue(try others().allSatisfy { $0.status == "active" && $0.displayText == "another session's words" })
        // Resume: the live session's Margins come off, and the other session's stay.
        let off = try LiveSessionWrites.takeOffBook(sessionId: "s1", bookItemId: "book", record: again.record, in: store)
        XCTAssertEqual(off.removedSession?.id, "s1")
        XCTAssertTrue(try store.loadInterjections(sessionId: placerSession).allSatisfy { $0.status == "deleted" })
        XCTAssertEqual(try others().filter { $0.status == "active" }.count, 2, "another session's Margin was deleted")
    }

    // MARK: A write that stops half way (#7236)

    /// On the store's own connection, so a TEMP trigger refuses its writes.
    private func execute(_ sql: String) throws {
        XCTAssertEqual(sqlite3_exec(store.db, sql, nil, nil, nil), SQLITE_OK, sql)
    }

    /// Stands in for a kill or failed write part way: the rows `condition` picks refuse the write, every other row saves.
    private func refuseWrites(_ event: String, when condition: String) throws {
        try execute("CREATE TEMP TRIGGER refuse_write BEFORE \(event) ON main.records WHEN \(condition) BEGIN SELECT RAISE(ABORT, 'refused'); END;")
    }

    private func allowWrites() throws { try execute("DROP TRIGGER refuse_write;") }

    private func activeTexts() throws -> [String] { try active().compactMap(\.displayText).sorted() }

    private func expectedTexts(_ counts: [String: Int]) -> [String] {
        counts.flatMap { id, count in (0..<count).map { "\(id) note \($0)" } }.sorted()
    }

    private func twoSessions() throws -> LiveSessionWrites.BookAppend {
        let newBook = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .audiobook, title: "The Tide Clock", author: nil, createdAt: day1))
        let first = try LiveSessionWrites.appendToBook(session("s1", at: day1, from: 0, count: 3), bookItemId: "book", newBook: newBook, record: nil, timeZone: utc, in: store)
        try first.record.save(in: root)
        try LiveSessionWrites.settleBookRecord(itemId: "book", directory: root, in: store)
        let second = try LiveSessionWrites.appendToBook(session("s2", at: day2, from: 1_800_000, count: 2), bookItemId: "book", newBook: nil, record: first.record, timeZone: utc, in: store)
        try LiveSessionWrites.settleBookRecord(itemId: "book", directory: root, in: store)
        return second
    }

    private func append(_ id: String, count: Int, record: LiveSessionRecord?) throws -> LiveSessionWrites.BookAppend {
        try LiveSessionWrites.appendToBook(session(id, at: day2, from: 1_800_000, count: count), bookItemId: "book", newBook: nil, record: record, timeZone: utc, in: store)
    }

    func testAResumeThatStopsHalfWayKeepsEveryMargin() throws {
        let second = try twoSessions()
        try refuseWrites("UPDATE", when: "NEW.kind = 'item'")
        XCTAssertThrowsError(try LiveSessionWrites.takeOffBook(sessionId: "s2", bookItemId: "book", record: second.record, in: store))
        try allowWrites()
        XCTAssertEqual(try activeTexts(), expectedTexts(["s1": 3, "s2": 2]))

        _ = try append("s2", count: 2, record: second.record)
        XCTAssertEqual(try activeTexts(), expectedTexts(["s1": 3, "s2": 2]))
    }

    func testASecondEndThatStopsHalfWayThenRetriedWritesEachMarginOnce() throws {
        let second = try twoSessions()
        try refuseWrites("UPDATE", when: "NEW.kind = 'item'")
        XCTAssertThrowsError(try append("s2", count: 3, record: second.record))
        try allowWrites()
        XCTAssertEqual(try activeTexts(), expectedTexts(["s1": 3, "s2": 2]))

        _ = try append("s2", count: 3, record: second.record)
        XCTAssertEqual(try activeTexts(), expectedTexts(["s1": 3, "s2": 3]))
    }

    /// The placer's sibling: one commit per Margin, so a retry after the second one failed wrote the first again.
    func testAnEndWhoseSecondMarginIsRefusedWritesEachMarginOnceWhenRetried() throws {
        let newBook = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .audiobook, title: "The Tide Clock", author: nil, createdAt: day1))
        try refuseWrites("INSERT", when: "NEW.kind = 'interjection' AND instr(NEW.payload, 's1 note 1') > 0")
        XCTAssertThrowsError(try LiveSessionWrites.appendToBook(session("s1", at: day1, from: 0, count: 3), bookItemId: "book", newBook: newBook, record: nil, timeZone: utc, in: store))
        try allowWrites()
        XCTAssertEqual(try activeTexts(), [])

        _ = try LiveSessionWrites.appendToBook(session("s1", at: day1, from: 0, count: 3), bookItemId: "book", newBook: newBook, record: nil, timeZone: utc, in: store)
        XCTAssertEqual(try activeTexts(), expectedTexts(["s1": 3]))
    }

    /// A kill after the database commit and before the record file: the file still names Margins the Resume deleted.
    func testAResumeKilledBeforeItsRecordFileDoesNotHideTheMargins() throws {
        _ = try twoSessions()
        let stale = try XCTUnwrap(LiveSessionRecord.load(itemId: "book", from: root))
        _ = try LiveSessionWrites.takeOffBook(sessionId: "s2", bookItemId: "book", record: stale, in: store)
        // No settle: the process died here. The next End loads the old file.
        _ = try append("s2", count: 2, record: stale)
        XCTAssertEqual(try activeTexts(), expectedTexts(["s1": 3, "s2": 2]))
    }

    func testAnEndKilledBeforeItsRecordFileIsWrittenOnce() throws {
        let second = try twoSessions()
        let third = session("s3", at: day2, from: 3_600_000, count: 2)
        let stale = second.record
        _ = try LiveSessionWrites.appendToBook(third, bookItemId: "book", newBook: nil, record: stale, timeZone: utc, in: store)
        let text = try store.loadItem(id: "book").text
        _ = try LiveSessionWrites.appendToBook(third, bookItemId: "book", newBook: nil, record: stale, timeZone: utc, in: store)
        XCTAssertEqual(try activeTexts(), expectedTexts(["s1": 3, "s2": 2, "s3": 2]))
        XCTAssertEqual(try store.loadItem(id: "book").text, text)
    }

    func testAnOwedRecordFileIsWrittenAtTheNextSettleAndGoesWithAPermanentDelete() throws {
        let second = try twoSessions()
        let appended = try append("s3", count: 1, record: second.record)
        XCTAssertEqual(LiveSessionRecord.load(itemId: "book", from: root)?.laterSessions?.count, 1)
        XCTAssertEqual(try LiveSessionWrites.settleBookRecords(directory: root, in: store), ["book"])
        XCTAssertEqual(LiveSessionRecord.load(itemId: "book", from: root)?.laterSessions?.count, appended.record.laterSessions?.count)
        XCTAssertEqual(try LiveSessionWrites.settleBookRecords(directory: root, in: store), [])

        _ = try append("s4", count: 1, record: appended.record)
        try store.deleteItem(id: "book")
        XCTAssertEqual(try LiveSessionWrites.settleBookRecords(directory: root, in: store), [])
    }
}
