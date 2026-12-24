import Foundation
import XCTest
@testable import SessionKit

/// #1989: an audiobook in another app or a paper book is one Library item; each session is appended to it, and only
/// the last block ever changes.
final class OutsideBookTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let day1 = ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")! // a Tuesday
    private let day2 = ISO8601DateFormatter().date(from: "2026-12-03T20:00:00Z")!

    private func audiobookSession(id: String, at start: Date, from startMs: Int, minutes: Double, endMs: Int?, estimate: Bool = false, margins: [Double] = [5, 20]) -> LiveSession {
        var session = LiveSession(id: id, kind: .audiobook, title: "", startedAt: start, endedAt: start.addingTimeInterval(minutes * 60), startPositionMs: startMs, endPositionMs: endMs)
        session.endPositionIsEstimate = estimate ? true : nil
        session.margins = margins.enumerated().map { index, minute in
            session.margin(id: "\(id)-m\(index)", text: "Note \(index) of \(id)", markedAt: start.addingTimeInterval(minute * 60))
        }
        return session
    }

    private func links(for plan: OutsideBookAppend.Plan) -> [String: String] {
        Dictionary(uniqueKeysWithValues: plan.placed.map { ($0.id, "saved-" + $0.id) })
    }

    // MARK: Append and take off

    func testFirstSessionMakesTheBooksFirstBlockWithItsDateAndRange() {
        let session = audiobookSession(id: "s1", at: day1, from: 2_480_000, minutes: 50, endMs: 5_500_000)
        let plan = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "The Tide Clock", bookText: "", record: nil, session: session, timeZone: utc)
        XCTAssertTrue(plan.text.hasPrefix("Tue 1 Dec, 41:20 to 1:31:40.\n\n"), plan.text)
        XCTAssertEqual(plan.textStart, 0)
        XCTAssertEqual(plan.placed.count, 2)
        for placed in plan.placed {
            let offset = plan.text.index(plan.text.startIndex, offsetBy: placed.charOffset!)
            XCTAssertTrue(plan.text[offset...].hasPrefix("5:00 into the session") || plan.text[offset...].hasPrefix("20:00 into the session"))
        }
        let record = OutsideBookAppend.record(plan, links: links(for: plan))
        XCTAssertEqual(record.itemId, "book")
        XCTAssertEqual(record.session.bookItemId, "book")
        XCTAssertEqual(record.session.title, "The Tide Clock")
        XCTAssertNil(record.laterSessions)
        XCTAssertEqual(record.savedMarginIds?["s1-m0"], "saved-s1-m0")
    }

    func testASecondSessionLeavesEarlierTextAndPlacesUnchanged() {
        let first = audiobookSession(id: "s1", at: day1, from: 0, minutes: 40, endMs: 2_480_000)
        let plan1 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: "", record: nil, session: first, timeZone: utc)
        let record1 = OutsideBookAppend.record(plan1, links: links(for: plan1))
        let second = audiobookSession(id: "s2", at: day2, from: 2_480_000, minutes: 30, endMs: nil)
        let plan2 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: plan1.text, record: record1, session: second, timeZone: utc)
        XCTAssertTrue(plan2.text.hasPrefix(plan1.text + "\n\n"))
        XCTAssertEqual(plan2.textStart, plan1.text.count + 2)
        XCTAssertTrue(plan2.placed.allSatisfy { ($0.charOffset ?? 0) >= plan2.textStart })
        XCTAssertTrue(plan2.replacedSavedMarginIds.isEmpty)
        let record2 = OutsideBookAppend.record(plan2, links: links(for: plan2))
        XCTAssertEqual(record2.session, record1.session)
        XCTAssertEqual(record2.placed, record1.placed)
        XCTAssertEqual(record2.laterSessions?.count, 1)
        XCTAssertEqual(record2.laterSessions?.first?.savedMarginIds?["s2-m1"], "saved-s2-m1")
        XCTAssertEqual(OutsideBookAppend.parts(of: record2).map(\.session.id), ["s1", "s2"])
    }

    func testEndingTheSameSessionTwiceAppendsItOnce() {
        let first = audiobookSession(id: "s1", at: day1, from: 0, minutes: 40, endMs: 2_480_000)
        let plan1 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: "", record: nil, session: first, timeZone: utc)
        let record1 = OutsideBookAppend.record(plan1, links: links(for: plan1))
        let second = audiobookSession(id: "s2", at: day2, from: 2_480_000, minutes: 30, endMs: 4_280_000)
        let plan2 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: plan1.text, record: record1, session: second, timeZone: utc)
        let record2 = OutsideBookAppend.record(plan2, links: links(for: plan2))
        let again = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: plan2.text, record: record2, session: second, timeZone: utc)
        XCTAssertEqual(again.text, plan2.text)
        XCTAssertEqual(again.textStart, plan2.textStart)
        XCTAssertEqual(Set(again.replacedSavedMarginIds), ["saved-s2-m0", "saved-s2-m1"])
        XCTAssertEqual(again.recordWithoutLinks.laterSessions?.count, 1)
        // The same first session twice, too.
        let firstAgain = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: plan1.text, record: record1, session: first, timeZone: utc)
        XCTAssertEqual(firstAgain.text, plan1.text)
        XCTAssertNil(firstAgain.recordWithoutLinks.laterSessions)
    }

    func testTakeOffRemovesOnlyTheLastBlock() {
        let first = audiobookSession(id: "s1", at: day1, from: 0, minutes: 40, endMs: 2_480_000)
        let plan1 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: "", record: nil, session: first, timeZone: utc)
        let record1 = OutsideBookAppend.record(plan1, links: links(for: plan1))
        let second = audiobookSession(id: "s2", at: day2, from: 2_480_000, minutes: 30, endMs: 4_280_000)
        let plan2 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: plan1.text, record: record1, session: second, timeZone: utc)
        let record2 = OutsideBookAppend.record(plan2, links: links(for: plan2))

        // Not the last session: nothing changes.
        let wrong = OutsideBookAppend.takeOff(sessionId: "s1", bookText: plan2.text, record: record2)
        XCTAssertEqual(wrong.text, plan2.text)
        XCTAssertEqual(wrong.record, record2)
        XCTAssertTrue(wrong.removedSavedMarginIds.isEmpty)

        let off = OutsideBookAppend.takeOff(sessionId: "s2", bookText: plan2.text, record: record2)
        XCTAssertEqual(off.text, plan1.text)
        XCTAssertEqual(off.record, record1)
        XCTAssertEqual(Set(off.removedSavedMarginIds), ["saved-s2-m0", "saved-s2-m1"])
        XCTAssertEqual(off.removedSession?.id, "s2")

        let empty = OutsideBookAppend.takeOff(sessionId: "s1", bookText: off.text, record: off.record)
        XCTAssertEqual(empty.text, "")
        XCTAssertNil(empty.record)
    }

    func testABookWhoseRecordWasLostKeepsItsTextWhenTheNextSessionIsTakenOff() {
        let earlier = "Mon 30 Nov, 0:00 to 40:00.\n\nEarlier notes the listener kept."
        let session = audiobookSession(id: "s9", at: day2, from: 2_400_000, minutes: 20, endMs: 3_600_000)
        let plan = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: earlier, record: nil, session: session, timeZone: utc)
        XCTAssertEqual(plan.textStart, earlier.count + 2)
        let record = OutsideBookAppend.record(plan, links: links(for: plan))
        XCTAssertEqual(record.firstTextStart, earlier.count + 2)
        // Ending it twice still appends once.
        let again = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: plan.text, record: record, session: session, timeZone: utc)
        XCTAssertEqual(again.text, plan.text)
        // Resume takes off only this block; the earlier text stays.
        let off = OutsideBookAppend.takeOff(sessionId: "s9", bookText: plan.text, record: record)
        XCTAssertEqual(off.text, earlier)
        XCTAssertNil(off.record)
        XCTAssertEqual(Set(off.removedSavedMarginIds), Set(links(for: plan).values))
    }

    func testASessionWithNoMarginsStillAppendsItsHeading() {
        let session = audiobookSession(id: "s1", at: day1, from: 0, minutes: 10, endMs: 600_000, margins: [])
        let plan = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: "", record: nil, session: session, timeZone: utc)
        XCTAssertEqual(plan.text, "Tue 1 Dec, 0:00 to 10:00.")
        XCTAssertTrue(plan.placed.isEmpty)
        XCTAssertEqual(OutsideBookWords.headerFootnote(session), "0:00 → 10:00 · No Margins")
    }

    // MARK: What a previous build reads

    func testAPreviousBuildStillReadsABookRecordAsOneSession() throws {
        struct TodaysRecord: Decodable {
            var itemId: String
            var session: LiveSession
            var placed: [LiveSessionAlignment.Placed]
            var savedMarginIds: [String: String]?
        }
        let first = audiobookSession(id: "s1", at: day1, from: 0, minutes: 40, endMs: 2_480_000)
        let plan1 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: "", record: nil, session: first, timeZone: utc)
        let record1 = OutsideBookAppend.record(plan1, links: links(for: plan1))
        let second = audiobookSession(id: "s2", at: day2, from: 2_480_000, minutes: 30, endMs: nil)
        let plan2 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: plan1.text, record: record1, session: second, timeZone: utc)
        let record2 = OutsideBookAppend.record(plan2, links: links(for: plan2))

        let directory = FileManager.default.temporaryDirectory.appending(path: "outside-book-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try record2.save(in: directory)
        let data = try Data(contentsOf: LiveSessionRecord.url(itemId: "book", in: directory))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601withFractions
        let old = try decoder.decode(TodaysRecord.self, from: data)
        XCTAssertEqual(old.session.id, "s1")
        XCTAssertEqual(old.placed.count, 2)
        XCTAssertEqual(LiveSessionRecord.load(itemId: "book", from: directory), record2)

        // The index sits in the same folder; loading every record skips it.
        try OutsideBookIndex(books: [.init(itemId: "book", kind: .audiobook, title: "T")]).save(in: directory)
        XCTAssertEqual(LiveSessionRecord.loadAll(from: directory).map(\.itemId), ["book"])
        // Removing the record leaves no record file (the index is the app's to update).
        LiveSessionRecord.remove(itemId: "book", from: directory)
        XCTAssertNil(LiveSessionRecord.load(itemId: "book", from: directory))
    }

    func testABookItemIsAPlainTextItem() throws {
        let item = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .paper, title: "  Middlemarch ", author: " ", createdAt: day1))
        XCTAssertEqual(item.mediaType, "text")
        XCTAssertEqual(item.title, "Middlemarch")
        XCTAssertNil(item.author)
        XCTAssertEqual(OutsideBook.kind(of: item), .paper)
        XCTAssertNil(OutsideBook.makeItem(id: "m", kind: .meeting, title: "Standup", author: nil, createdAt: day1))
        var old = item
        old.externalReferenceType = "manual"
        XCTAssertNil(OutsideBook.kind(of: old), "an earlier \"Audiobook session\" item is not a book")
        // The Library files an audiobook book under Audiobook and a paper book under Text (Design, screen 8).
        let audiobook = try XCTUnwrap(OutsideBook.makeItem(id: "a", kind: .audiobook, title: "T", author: nil, createdAt: day1))
        XCTAssertEqual(LibraryRowWording.contentType(mediaType: audiobook.mediaType, sourceReference: audiobook.externalReference,
                                                     sourceReferenceType: audiobook.externalReferenceType), .audiobook)
        XCTAssertEqual(LibraryRowWording.contentType(mediaType: item.mediaType, sourceReference: item.externalReference,
                                                     sourceReferenceType: item.externalReferenceType), .text)
    }

    // MARK: Places

    func testEachMarginsPlaceSaysOnlyWhatIsKnown() {
        // Worked out: about.
        var audio = audiobookSession(id: "a", at: day1, from: 0, minutes: 60, endMs: nil, margins: [10])
        XCTAssertEqual(OutsideBookPlaces.label(for: audio.margins[0], in: audio), "about 10:00")
        // End said at 1.5×: the estimate follows it, still about.
        audio.endPositionMs = 5_400_000
        XCTAssertEqual(OutsideBookPlaces.label(for: audio.margins[0], in: audio), "about 15:00")
        // Said as a clock.
        var said = audio.margins[0]
        said.place = LiveSessionPlace.time(ms: 3_150_000)
        XCTAssertEqual(OutsideBookPlaces.label(for: said, in: audio), "52:30")
        // Slid by hand.
        var slid = audio.margins[0]
        slid.listenerPositionMs = 600_000
        XCTAssertEqual(OutsideBookPlaces.label(for: slid, in: audio), "10:00")
        // Chapter plus time.
        var chapter = audio.margins[0]
        chapter.place = LiveSessionPlace(unit: .chapter, value: 7)
        XCTAssertEqual(OutsideBookPlaces.label(for: chapter, in: audio), "chapter 7, about 15:00")
        // No start said: nothing to work out.
        var unknown = audio
        unknown.startPositionMs = nil
        unknown.endPositionMs = nil
        XCTAssertNil(OutsideBookPlaces.label(for: unknown.margins[0], in: unknown))

        // A paper book: a page said, between pages, and never a clock.
        var paper = LiveSession(id: "p", kind: .paper, startedAt: day1, endedAt: day1.addingTimeInterval(3_600), startPositionMs: 0)
        paper.startPlace = LiveSessionPlace(unit: .page, value: 100)
        paper.endPlace = LiveSessionPlace(unit: .page, value: 140)
        var page = paper.margin(id: "p1", text: "x", markedAt: day1.addingTimeInterval(600))
        page.place = LiveSessionPlace(unit: .page, value: 118)
        let between = paper.margin(id: "p2", text: "y", markedAt: day1.addingTimeInterval(1_800))
        paper.margins = [page, between]
        XCTAssertEqual(OutsideBookPlaces.label(for: page, in: paper), "page 118")
        let estimated = OutsideBookPlaces.label(for: between, in: paper)
        XCTAssertTrue(estimated?.hasPrefix("about page ") ?? false, estimated ?? "nil")
        var clockOnPaper = between
        clockOnPaper.place = LiveSessionPlace.time(ms: 60_000)
        XCTAssertFalse(OutsideBookPlaces.label(for: clockOnPaper, in: paper)?.contains(":") ?? false)
        // A page read from a photo and kept by the listener is a page said.
        var photo = paper.margin(id: "p3", text: "z", markedAt: day1.addingTimeInterval(2_400))
        photo.place = LiveSessionPlace(unit: .page, value: 131)
        XCTAssertEqual(OutsideBookPlaces.label(for: photo, in: paper), "page 131")
    }

    /// #5882: the End sheet's Book menu is "Book" to VoiceOver, with the choice as its value and no "⌄".
    func testBookMenuSpeaksBookAndTheChoice() {
        XCTAssertEqual(OutsideBookMenuWords.accessibilityLabel, "Book")
        XCTAssertEqual(OutsideBookMenuWords.visibleLabel(chosen: nil), "Choose ⌄")
        XCTAssertEqual(OutsideBookMenuWords.accessibilityValue(chosen: nil), "Not chosen")
        XCTAssertEqual(OutsideBookMenuWords.visibleLabel(chosen: "The Tide Clock"), "The Tide Clock ⌄")
        XCTAssertEqual(OutsideBookMenuWords.accessibilityValue(chosen: "The Tide Clock"), "The Tide Clock")
        XCTAssertEqual(OutsideBookMenuWords.accessibilityValue(chosen: OutsideBookMenuWords.notABook), "Not a book")
        for blank in ["", "  ", "\n"] {
            XCTAssertEqual(OutsideBookMenuWords.accessibilityValue(chosen: blank), "Not chosen")
            XCTAssertEqual(OutsideBookMenuWords.visibleLabel(chosen: blank), "Choose ⌄")
        }
        XCTAssertFalse(OutsideBookMenuWords.accessibilityValue(chosen: "Dune").contains("⌄"))
    }

    func testTheStopAndTheWordsAroundIt() {
        let said = audiobookSession(id: "s", at: day1, from: 2_480_000, minutes: 50, endMs: 5_500_000)
        XCTAssertEqual(OutsideBookStop.from(said)?.label, "1:31:40")
        let estimated = audiobookSession(id: "s", at: day1, from: 0, minutes: 50, endMs: 4_990_000, estimate: true)
        XCTAssertEqual(OutsideBookStop.from(estimated)?.label, "about 1:23:10")
        XCTAssertEqual(OutsideBookWords.range(of: estimated, joiner: " → "), "0:00 → about 1:23:10")
        XCTAssertEqual(OutsideBookWords.pickUpFootnote(kind: .audiobook, stop: OutsideBookStop.from(said)), "Audiobook · stopped at 1:31:40")
        XCTAssertEqual(
            OutsideBookWords.libraryDetail(author: "Ines Harrow", kind: .audiobook, stop: OutsideBookStop.from(estimated)),
            "Ines Harrow · Audiobook · at about 1:23:10"
        )
        XCTAssertEqual(
            OutsideBookWords.pickUpAccessibility(title: "The Tide Clock", kind: .audiobook, stop: OutsideBookStop.from(said)),
            "The Tide Clock, audiobook, stopped at 1:31:40. Opens the start."
        )

        var paper = LiveSession(id: "p", kind: .paper, startedAt: day1, endedAt: day1.addingTimeInterval(600))
        paper.startPlace = LiveSessionPlace(unit: .page, value: 112)
        paper.endPlace = LiveSessionPlace(unit: .page, value: 131)
        XCTAssertEqual(OutsideBookWords.range(of: paper, joiner: " → "), "pages 112 → 131")
        XCTAssertEqual(OutsideBookWords.libraryDetail(author: nil, kind: .paper, stop: OutsideBookStop.from(paper)), "Paper book · at page 131")
        XCTAssertEqual(OutsideBookStop.from(paper)?.fieldText, "131")

        XCTAssertEqual(OutsideBookWords.startButton(kind: .audiobook, fieldText: "0:00"), "Start at 0:00")
        XCTAssertEqual(OutsideBookWords.startButton(kind: .audiobook, fieldText: "2:15"), "Start at 2:15")
        XCTAssertEqual(OutsideBookWords.startButton(kind: .paper, fieldText: "40"), "Start at page 40")
        XCTAssertEqual(OutsideBookWords.startButton(kind: .paper, fieldText: ""), "Start")
        XCTAssertEqual(OutsideBookWords.endButton(kind: .audiobook, fieldText: "1:23:10", isEstimate: true), "End at about 1:23:10")
        XCTAssertEqual(OutsideBookWords.endButton(kind: .audiobook, fieldText: "1:31:40", isEstimate: false), "End at 1:31:40")
    }

    func testABookSessionEndedWithNoEndSheetGetsTheEstimateAsItsStop() {
        var watchEnded = audiobookSession(id: "w", at: day1, from: 600_000, minutes: 30, endMs: nil)
        OutsideBookEndEstimate.applyIfUnknown(to: &watchEnded)
        XCTAssertEqual(watchEnded.endPositionMs, 600_000 + 30 * 60_000)
        XCTAssertEqual(watchEnded.endPositionIsEstimate, true)
        // A said stop, a running session and an unknown start are left alone.
        var said = audiobookSession(id: "s", at: day1, from: 0, minutes: 30, endMs: 1_000_000)
        OutsideBookEndEstimate.applyIfUnknown(to: &said)
        XCTAssertEqual(said.endPositionMs, 1_000_000)
        XCTAssertNil(said.endPositionIsEstimate)
        var running = audiobookSession(id: "r", at: day1, from: 0, minutes: 30, endMs: nil)
        running.endedAt = nil
        OutsideBookEndEstimate.applyIfUnknown(to: &running)
        XCTAssertNil(running.endPositionMs)
        var blankStart = LiveSession(id: "b", kind: .audiobook, title: "", startedAt: day1, endedAt: day1.addingTimeInterval(600))
        OutsideBookEndEstimate.applyIfUnknown(to: &blankStart)
        XCTAssertNil(blankStart.endPositionMs)
        XCTAssertNil(blankStart.endPositionIsEstimate)
    }

    func testTheMovedInRowNamesItsSource() {
        XCTAssertEqual(OutsideBookWords.movedInRow(sourceTitles: ["Quick session"], marginCount: 1), "Moved in · from a quick session · 1 Margin")
        XCTAssertEqual(OutsideBookWords.movedInRow(sourceTitles: ["Walk notes", "Walk notes "], marginCount: 2), "Moved in · from “Walk notes” · 2 Margins")
        XCTAssertEqual(OutsideBookWords.movedInRow(sourceTitles: ["A", "B"], marginCount: 2), "Moved in · from 2 sessions · 2 Margins")
        XCTAssertEqual(OutsideBookWords.movedInRow(sourceTitles: [nil], marginCount: 1), "Moved in · from another session · 1 Margin")
    }

    func testTheReadingViewHasOneHeadingPerSessionThenMovedIn() {
        let first = audiobookSession(id: "s1", at: day1, from: 0, minutes: 40, endMs: 2_480_000)
        let plan1 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: "", record: nil, session: first, timeZone: utc)
        let second = audiobookSession(id: "s2", at: day2, from: 2_480_000, minutes: 30, endMs: nil)
        let plan2 = OutsideBookAppend.plan(
            bookItemId: "book", bookTitle: "T", bookText: plan1.text, record: OutsideBookAppend.record(plan1, links: links(for: plan1)),
            session: second, timeZone: utc)
        let record = OutsideBookAppend.record(plan2, links: links(for: plan2))
        func thread(_ savedId: String) -> MarginsTabList.Thread {
            MarginsTabList.threads([MarginsControlCenter.Row(
                reference: .local(LiveSessionMarginPlacer.savedKey(itemId: "book", savedId: savedId)), depth: 0, senderLabel: "You", hearing: .yours,
                words: .text(savedId), leadIn: nil, timeMs: nil, isStarred: false, note: nil)])[0]
        }
        // Another session's Margin with a linked Margin's bare id is moved in, not that session's (#6435).
        let elsewhere = MarginsTabList.threads([MarginsControlCenter.Row(
            reference: .local("session-book-other::saved-s1-m0"), depth: 0, senderLabel: "You", hearing: .yours,
            words: .text("elsewhere"), leadIn: nil, timeMs: nil, isStarred: false, note: nil)])[0]
        let threads = ["saved-s2-m1", "moved", "saved-s1-m1", "saved-s1-m0", "saved-s2-m0"].map(thread) + [elsewhere]
        let sections = MarginsReadingSections.outsideBook(record: record, threads: threads, timeZone: utc)
        XCTAssertEqual(sections.map(\.title), ["Tue 1 Dec", "Thu 3 Dec", "Moved in"])
        XCTAssertEqual(sections[0].range, "0:00 → 41:20")
        XCTAssertEqual(sections.map { $0.threads.map(\.root.row.id) }.map(\.count), [2, 2, 2])
        XCTAssertEqual(sections[0].threads.map { MarginsReadingSections.notebookId(for: $0.root.row) }, ["saved-s1-m0", "saved-s1-m1"])
        XCTAssertEqual(sections[2].threads.map { MarginsReadingSections.notebookId(for: $0.root.row) }, ["moved", "saved-s1-m0"])
    }

    func testTheEndSheetsEstimate() {
        let running = LiveSession(id: "s", kind: .audiobook, startedAt: day1, startPositionMs: 2_480_000)
        let estimate = OutsideBookEndEstimate.estimate(for: running, at: day1.addingTimeInterval(2_510))
        XCTAssertEqual(estimate, OutsideBookStop(positionMs: 4_990_000, isEstimate: true))
        XCTAssertEqual(estimate?.label, "about 1:23:10")
        XCTAssertNil(OutsideBookEndEstimate.estimate(for: LiveSession(id: "s", kind: .audiobook, startedAt: day1), at: day1))

        var paper = LiveSession(id: "p", kind: .paper, startedAt: day1)
        paper.startPlace = LiveSessionPlace(unit: .page, value: 112)
        var margin = paper.margin(id: "m", text: "x", markedAt: day1.addingTimeInterval(60))
        margin.place = LiveSessionPlace(unit: .page, value: 120)
        paper.margins = [margin]
        XCTAssertEqual(OutsideBookEndEstimate.estimate(for: paper, at: day1)?.place?.label, "page 120")
    }

    func testChangingWhereIStoppedKeepsItAsSaidAndRefusesAStopBeforeTheStart() throws {
        let estimated = audiobookSession(id: "s1", at: day1, from: 600_000, minutes: 50, endMs: 3_600_000, estimate: true)
        let plan = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "T", bookText: "", record: nil, session: estimated, timeZone: utc)
        let record = OutsideBookAppend.record(plan, links: links(for: plan))
        let read = OutsideBookField.read(kind: .audiobook, text: "1:31:40")
        let changed = try XCTUnwrap(OutsideBookAppend.changeStop(sessionId: "s1", to: read, in: record))
        XCTAssertEqual(OutsideBookStop.from(changed.session)?.label, "1:31:40")
        XCTAssertNotEqual(OutsideBookPlaces.label(for: changed.session.margins[1], in: changed.session),
                          OutsideBookPlaces.label(for: record.session.margins[1], in: record.session))
        XCTAssertNil(OutsideBookAppend.changeStop(sessionId: "s1", to: OutsideBookField.read(kind: .audiobook, text: "5:00"), in: record))
        XCTAssertNil(OutsideBookAppend.changeStop(sessionId: "nope", to: read, in: record))
    }

    func testARunningSessionKeepsItsBookAcrossARelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "outside-relaunch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var running = LiveSession(id: "s", kind: .paper, title: "Middlemarch", startedAt: day1)
        running.bookItemId = "book"
        running.bookAuthor = "George Eliot"
        try LiveSessionStore.save(running, in: directory)
        let loaded = try XCTUnwrap(LiveSessionStore.load(from: directory))
        XCTAssertEqual(loaded.bookItemId, "book")
        XCTAssertEqual(loaded.bookAuthor, "George Eliot")
    }

    // MARK: The index

    func testPickUpIsNewestFirstLeavesFinishedOutAndHoldsThree() {
        let index = OutsideBookIndex(books: [
            .init(itemId: "a", kind: .audiobook, title: "A", lastEndedAt: day1),
            .init(itemId: "b", kind: .paper, title: "B", lastEndedAt: day2),
            .init(itemId: "c", kind: .audiobook, title: "C", lastEndedAt: day2.addingTimeInterval(60), isFinished: true),
            .init(itemId: "d", kind: .audiobook, title: "D", lastEndedAt: day1.addingTimeInterval(60)),
            .init(itemId: "e", kind: .audiobook, title: "E"),
        ])
        XCTAssertEqual(index.pickUp().map(\.itemId), ["b", "d", "a"])
        XCTAssertEqual(OutsideBookIndex().pickUp(), [])
    }

    func testTheIndexIsBuiltFromItemsAndRecordsAndRoundTrips() throws {
        let first = audiobookSession(id: "s1", at: day1, from: 0, minutes: 40, endMs: 2_480_000)
        let plan = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "The Tide Clock", bookText: "", record: nil, session: first, timeZone: utc)
        let record = OutsideBookAppend.record(plan, links: links(for: plan))
        var book = try XCTUnwrap(OutsideBook.makeItem(id: "book", kind: .audiobook, title: "The Tide Clock", author: "Ines Harrow", createdAt: day1))
        let other = Item(id: "old", title: "Audiobook session", mediaType: "text", text: "x", externalReference: "live-session", status: "ready", externalReferenceType: "manual")
        var index = OutsideBookIndex.rebuild(items: [book, other], records: [record])
        XCTAssertEqual(index.books.count, 1)
        let entry = try XCTUnwrap(index.entry(itemId: "book"))
        XCTAssertEqual(entry.stop?.label, "41:20")
        XCTAssertEqual(entry.sessionCount, 1)
        XCTAssertEqual(entry.marginCount, 2)
        XCTAssertEqual(entry.author, "Ines Harrow")

        book.sourceCompletedAt = day2
        index.update(itemId: "book", with: OutsideBookIndex.entry(for: book, record: record))
        XCTAssertEqual(index.pickUp(), [])

        let directory = FileManager.default.temporaryDirectory.appending(path: "outside-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(OutsideBookIndex.load(from: directory))
        try index.save(in: directory)
        XCTAssertEqual(OutsideBookIndex.load(from: directory), index)
    }

    // MARK: Resume and the record's readers

    func testResumeReopensASessionAppendedToItsBookButNoOtherSavedSession() throws {
        var ended = audiobookSession(id: "s", at: day1, from: 0, minutes: 20, endMs: 1_200_000)
        ended.bookItemId = "book"
        ended.savedItemId = "book"
        let resumed = try XCTUnwrap(LiveSessionWatchSessions.resume(id: "s", at: day1.addingTimeInterval(20 * 60 + 60), sessions: ["s": ended]))
        XCTAssertNil(resumed.savedItemId)
        XCTAssertNil(resumed.endedAt)
        XCTAssertEqual(resumed.bookItemId, "book")

        var savedElsewhere = ended
        savedElsewhere.bookItemId = nil
        XCTAssertNil(LiveSessionWatchSessions.resume(id: "s", at: day1.addingTimeInterval(20 * 60 + 60), sessions: ["s": savedElsewhere]))

        // A later session already appended to the same book: only the last block can come off, so A stays ended.
        var later = audiobookSession(id: "t", at: day1.addingTimeInterval(20 * 60 + 30), from: 1_200_000, minutes: 1, endMs: 1_260_000)
        later.bookItemId = "book"
        later.savedItemId = "book"
        XCTAssertNil(LiveSessionWatchSessions.resume(id: "s", at: day1.addingTimeInterval(20 * 60 + 90), sessions: ["s": ended, "t": later]))
    }

    func testMarkdownHasOneSectionPerSessionAndCurrentFollowsEachSession() throws {
        let first = audiobookSession(id: "s1", at: day1, from: 0, minutes: 40, endMs: 2_480_000)
        let plan1 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "The Tide Clock", bookText: "", record: nil, session: first, timeZone: utc)
        let record1 = OutsideBookAppend.record(plan1, links: links(for: plan1))
        let second = audiobookSession(id: "s2", at: day2, from: 2_480_000, minutes: 30, endMs: nil)
        let plan2 = OutsideBookAppend.plan(bookItemId: "book", bookTitle: "The Tide Clock", bookText: plan1.text, record: record1, session: second, timeZone: utc)
        let record = OutsideBookAppend.record(plan2, links: links(for: plan2))

        let markdown = LiveSessionMarkdown.render(record, timeZone: utc)
        XCTAssertTrue(markdown.contains("## Tue 1 Dec · 0:00 → 41:20"), markdown)
        XCTAssertTrue(markdown.contains("## Thu 3 Dec · from 41:20"), markdown)
        XCTAssertTrue(markdown.contains("**About 46:20.** Note 0 of s2"), markdown)
        XCTAssertFalse(markdown.contains("Position:"))

        // One Margin of the second session deleted, one edited, one added on the book later.
        let now: [LiveSessionRecord.CurrentMargin] = [
            .init(id: "saved-s1-m0", text: "Note 0 of s1", mediaTimeMs: nil, createdAt: day1),
            .init(id: "saved-s1-m1", text: "Note 1 of s1", mediaTimeMs: nil, createdAt: day1),
            .init(id: "saved-s2-m0", text: "Edited", mediaTimeMs: nil, createdAt: day2),
            .init(id: "moved", text: "Moved in", mediaTimeMs: nil, createdAt: day2),
        ]
        let current = try XCTUnwrap(record.current(now))
        XCTAssertEqual(current.session.margins.count, 2)
        let later = try XCTUnwrap(current.laterSessions?.first)
        XCTAssertEqual(later.session.margins.map(\.text), ["Edited", "Moved in"])
        XCTAssertEqual(later.placed.last?.addedLater, true)

        XCTAssertEqual(TodaysMarginsDigest.madeAt(records: [record])[LiveSessionMarginPlacer.savedKey(itemId: "book", savedId: "saved-s2-m1")], second.margins[1].markedAt)
    }
}
