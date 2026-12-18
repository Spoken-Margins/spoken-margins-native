import Foundation
import SQLite3
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #6061: the phone suggests a project for each Margin, the listener files it, and only filed Margins reach a project's
/// folder. Projects live in their own file so the last shipped build never writes every Margin into one.
final class MarginFilingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "margin-filing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private let spoken = MarginProjectSuggestion.Candidate(
        id: "p-sm", name: "Spoken Margins", note: "App bugs, TestFlight builds, onboarding",
        examples: ["Share sheet freezes on build 39"])
    private let house = MarginProjectSuggestion.Candidate(id: "p-house", name: "House", note: "Roof, garden, bills")

    // MARK: - The book

    func testASuggestionDeliversNothingUntilTheListenerFilesIt() {
        var book = MarginFilingBook()
        book.recordSuggestion(marginID: "m1", sessionID: "s1", itemID: "i1", projectID: "p-sm", projectsKey: "k")
        XCTAssertEqual(book.chipState("m1"), .suggested(projectID: "p-sm"))
        XCTAssertTrue(book.filedMarginIDs(project: "p-sm").isEmpty, "a suggestion writes no note")

        let sessions = book.file(marginID: "m1", sessionID: "s1", itemID: "i1", in: "p-sm")
        XCTAssertEqual(sessions, ["s1"])
        XCTAssertEqual(book.chipState("m1"), .filed(projectID: "p-sm"))
        XCTAssertEqual(book.filedMarginIDs(project: "p-sm"), ["m1"])
        XCTAssertTrue(book.file(marginID: "m1", sessionID: "s1", itemID: "i1", in: "p-sm").isEmpty, "the same pick changes nothing")
    }

    func testNotFiledStopsSuggestionsAndALateAnswerChangesNothing() {
        var book = MarginFilingBook()
        book.recordSuggestion(marginID: "m1", sessionID: "s1", itemID: "i1", projectID: "p-sm", projectsKey: "k")
        book.file(marginID: "m1", sessionID: "s1", itemID: "i1", in: nil)
        XCTAssertEqual(book.chipState("m1"), .none)
        XCTAssertFalse(book.needsAsk("m1", projectsKey: "other"), "an answered Margin is never asked again")
        book.recordSuggestion(marginID: "m1", sessionID: "s1", itemID: "i1", projectID: "p-house", projectsKey: "other")
        XCTAssertEqual(book.chipState("m1"), .none)
    }

    func testAMarginIsAskedOnceAndAgainOnlyWhenTheProjectsChange() {
        var book = MarginFilingBook()
        XCTAssertTrue(book.needsAsk("m1", projectsKey: "k1"))
        book.recordSuggestion(marginID: "m1", sessionID: "s1", itemID: "i1", projectID: nil, projectsKey: "k1")
        XCTAssertFalse(book.needsAsk("m1", projectsKey: "k1"), "none is an answer too")
        XCTAssertEqual(book.chipState("m1"), .none)
        XCTAssertTrue(book.needsAsk("m1", projectsKey: "k2"))
    }

    func testFileAllFilesOnlyPendingSuggestionsAndUndoPutsThemBack() {
        var book = MarginFilingBook()
        book.recordSuggestion(marginID: "a", sessionID: "s1", itemID: "i1", projectID: "p-sm", projectsKey: "k")
        book.recordSuggestion(marginID: "b", sessionID: "s1", itemID: "i1", projectID: "p-house", projectsKey: "k")
        book.recordSuggestion(marginID: "c", sessionID: "s2", itemID: "i1", projectID: nil, projectsKey: "k")
        book.recordSuggestion(marginID: "d", sessionID: "s2", itemID: "i1", projectID: "p-sm", projectsKey: "k")
        book.file(marginID: "d", sessionID: "s2", itemID: "i1", in: "p-house")

        let result = book.fileAllSuggested(["a", "b", "c", "d"])
        XCTAssertEqual(result.undo.map(\.marginID), ["a", "b"])
        XCTAssertEqual(result.sessions, ["s1"])
        XCTAssertEqual(book.filedMarginIDs(project: "p-sm"), ["a"])
        XCTAssertEqual(book.filedMarginIDs(project: "p-house"), ["b", "d"], "the listener's own pick for d stands")

        XCTAssertEqual(book.restore(result.undo), ["s1"])
        XCTAssertEqual(book.chipState("a"), .suggested(projectID: "p-sm"))
        XCTAssertEqual(book.chipState("b"), .suggested(projectID: "p-house"))
        XCTAssertEqual(book.filedMarginIDs(project: "p-house"), ["d"])
    }

    func testMovingAMarginRebuildsItsSessionAndRemovingAProjectClearsItsFilings() {
        var book = MarginFilingBook()
        book.file(marginID: "a", sessionID: "s1", itemID: "i1", in: "p-sm")
        XCTAssertEqual(book.file(marginID: "a", sessionID: "s1", itemID: "i1", in: "p-house"), ["s1"])
        XCTAssertTrue(book.filedMarginIDs(project: "p-sm").isEmpty)
        book.recordSuggestion(marginID: "b", sessionID: "s2", itemID: "i2", projectID: "p-house", projectsKey: "k")

        XCTAssertEqual(book.removeProject("p-house"), ["s1"])
        XCTAssertEqual(book.chipState("a"), .none)
        XCTAssertEqual(book.chipState("b"), .none)
        XCTAssertTrue(book.needsAsk("a", projectsKey: "k"), "a Margin un-filed by a removed project is asked again")
    }

    func testRecentlyFiledIsNewestFirstAndCapped() {
        var book = MarginFilingBook()
        for n in 1...5 {
            book.file(marginID: "m\(n)", sessionID: "s", itemID: "i", in: "p", now: Date(timeIntervalSince1970: Double(n) * 100))
        }
        XCTAssertEqual(book.recentlyFiled(project: "p", limit: 3).map(\.marginID), ["m5", "m4", "m3"])
        XCTAssertEqual(book.filedCounts(), ["p": 5])
    }

    func testTheStoreRoundTripsAndAMissingFileIsAnEmptyBook() throws {
        let store = MarginFilingStore(fileURL: directory.appending(path: "MarginFilings.json"))
        XCTAssertEqual(try store.load(), MarginFilingBook())
        var book = MarginFilingBook(startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        book.recordSuggestion(marginID: "m1", sessionID: "s1", itemID: "i1", projectID: "p", projectsKey: "k")
        book.file(marginID: "m2", sessionID: "s1", itemID: "i1", in: "p", now: Date(timeIntervalSince1970: 1_800_000_100))
        try store.save(book)
        XCTAssertEqual(try store.load(), book)
    }

    func testAnUnreadableFileThrowsRatherThanBeReplaced() throws {
        let url = directory.appending(path: "MarginFilings.json")
        try Data("{not json".utf8).write(to: url)
        XCTAssertThrowsError(try MarginFilingStore(fileURL: url).load())
    }

    // MARK: - The bar

    func testTheBarShowsForTwoOrMorePendingAndCountsInProjectOrder() {
        var book = MarginFilingBook()
        let projects = [(id: "p-sm", name: "Spoken Margins"), (id: "p-house", name: "House")]
        book.recordSuggestion(marginID: "a", sessionID: "s", itemID: "i", projectID: "p-house", projectsKey: "k")
        XCTAssertNil(MarginFilingBar.decide(book: book, shown: ["a"], projects: projects), "one Margin needs no bar")
        book.recordSuggestion(marginID: "b", sessionID: "s", itemID: "i", projectID: "p-sm", projectsKey: "k")
        book.recordSuggestion(marginID: "c", sessionID: "s", itemID: "i", projectID: "p-gone", projectsKey: "k")
        let bar = MarginFilingBar.decide(book: book, shown: ["a", "b", "c"], projects: projects)
        XCTAssertEqual(bar?.marginIDs, ["a", "b"], "a suggestion for a removed project is never filed")
        XCTAssertEqual(bar?.title, "File 2 as suggested")
        XCTAssertEqual(bar?.countsLine, "Spoken Margins 1 · House 1")
        XCTAssertEqual(MarginFilingWords.barCounts([("A", 1), ("B", 2), ("C", 3)]), "3 projects")
    }

    // MARK: - The question and the answer

    func testThePromptCarriesOnlyWhatIsOnThePhoneAndCapsEachPart() {
        let long = String(repeating: "word ", count: 400)
        let prompt = MarginProjectSuggestion.prompt(itemTitle: "Weekly product sync", words: long, projects: [spoken, house])
        XCTAssertTrue(prompt.contains("1. Spoken Margins - App bugs, TestFlight builds, onboarding"))
        XCTAssertTrue(prompt.contains("2. House - Roof, garden, bills"))
        XCTAssertTrue(prompt.contains("Filed here before: \"Share sheet freezes on build 39\""))
        XCTAssertTrue(prompt.contains("Heard in: Weekly product sync"))
        XCTAssertTrue(prompt.contains("Answer with one number from 0 to 2."))
        let noteLine = prompt.split(separator: "\n").first { $0.hasPrefix("Note:") } ?? ""
        XCTAssertLessThanOrEqual(noteLine.count, MarginProjectSuggestion.wordsLimit + 12)

        let many = (1...20).map { MarginProjectSuggestion.Candidate(id: "p\($0)", name: "Project \($0)") }
        let capped = MarginProjectSuggestion.prompt(itemTitle: nil, words: "Hello there", projects: many)
        XCTAssertTrue(capped.contains("12. Project 12"))
        XCTAssertFalse(capped.contains("13. Project 13"))
        XCTAssertFalse(capped.contains("Heard in:"))
    }

    /// The answer table (#6061): numbers with neighbours, zero, out of range, names, and replies that name two projects.
    func testTheAnswerIsReadAsAProjectOnlyWhenItIsUnambiguous() {
        let projects = [spoken, house]
        let rows: [(String, String?)] = [
            ("1", "p-sm"), ("2", "p-house"), (" 2\n", "p-house"), ("2.", "p-house"), ("Project 2", "p-house"),
            ("Answer: 1", "p-sm"), ("0", nil), ("3", nil), ("12", nil), ("", nil), ("none", nil), ("I don't know", nil),
            ("House", "p-house"), ("house.", "p-house"), ("Spoken Margins", "p-sm"),
            ("Spoken Margins or House", nil),
        ]
        for (reply, expected) in rows {
            XCTAssertEqual(MarginProjectSuggestion.parse(reply, projects: projects), expected, "reply \(reply.debugDescription)")
        }
    }

    /// A project whose name holds a number: its name alone is that project, not the project at that number.
    func testAReplyThatIsANumberedProjectsNameIsThatProject() {
        let q3 = MarginProjectSuggestion.Candidate(id: "p-q3", name: "Q3 planning")
        let projects = [spoken, house, q3]
        XCTAssertEqual(MarginProjectSuggestion.parse("Q3 planning", projects: projects), "p-q3")
        XCTAssertEqual(MarginProjectSuggestion.parse("q3 Planning.", projects: projects), "p-q3")
        XCTAssertEqual(MarginProjectSuggestion.parse("3", projects: projects), "p-q3")
        XCTAssertEqual(MarginProjectSuggestion.parse("1", projects: projects), "p-sm")
    }

    func testTheProjectsKeyIgnoresExamplesButNotNamesOrNotes() {
        var withExample = house
        withExample.examples = ["Gutters"]
        XCTAssertEqual(MarginProjectSuggestion.projectsKey([spoken, house]), MarginProjectSuggestion.projectsKey([spoken, withExample]))
        var renamed = house
        renamed.name = "Home"
        XCTAssertNotEqual(MarginProjectSuggestion.projectsKey([spoken, house]), MarginProjectSuggestion.projectsKey([spoken, renamed]))
        var noted = house
        noted.note = "Roof only"
        XCTAssertNotEqual(MarginProjectSuggestion.projectsKey([spoken, house]), MarginProjectSuggestion.projectsKey([spoken, noted]))
    }

    func testOnlyWordsTheModelCanReadAreAskedAbout() {
        XCTAssertNil(MarginProjectSuggestion.usableWords(nil))
        XCTAssertNil(MarginProjectSuggestion.usableWords("  \n"))
        XCTAssertNil(MarginProjectSuggestion.usableWords("ok"))
        XCTAssertEqual(MarginProjectSuggestion.usableWords("  Call the roofer "), "Call the roofer")
    }

    // MARK: - Projects stay out of the folders' file

    func testProjectsAreSavedApartSoAnOlderBuildNeverSeesOne() throws {
        let store = GrownNotesDestinationStore(fileURL: directory.appending(path: "GrownNotesDestinations.json"))
        XCTAssertEqual(store.projectsFileURL.lastPathComponent, "ProjectFolders.json")
        let vault = GrownNotesDestination(name: "My Vault", bookmark: Data([1]), notesSubfolder: "Spoken Margins", linksNotes: true)
        var project = GrownNotesDestination(name: "House", bookmark: Data([2]), notesSubfolder: nil, linksNotes: false)
        project.filedOnly = true
        project.filingNote = "Roof, garden, bills"

        try store.save([vault])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.projectsFileURL.path), "no project, no new file")

        try store.save([vault, project])
        let loaded = try store.load()
        XCTAssertEqual(loaded.map(\.name), ["My Vault", "House"])
        XCTAssertEqual(loaded.last?.filedOnly, true)
        XCTAssertEqual(loaded.last?.filingNote, "Roof, garden, bills")

        // What a build from before #6061 reads: the folders' file alone, which holds no project.
        let foldersFile = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertFalse(foldersFile.contains("House"))
        XCTAssertFalse(foldersFile.contains("filedOnly\" : true"))

        // Removing the last project empties its file rather than leaving it behind.
        try store.save([vault])
        XCTAssertEqual(try store.load().map(\.name), ["My Vault"])
    }

    func testAProjectFoundInTheFoldersFileIsNeverDeliveredAsAFolder() throws {
        let store = GrownNotesDestinationStore(fileURL: directory.appending(path: "grown.json"))
        XCTAssertEqual(store.projectsFileURL.lastPathComponent, "grown.json.projects.json")
        var stray = GrownNotesDestination(name: "Stray", bookmark: Data([3]), notesSubfolder: nil, linksNotes: false)
        stray.filedOnly = true
        // Written by hand into the folders' file, as no build of ours does.
        let encoder = JSONEncoder()
        let body = "{\"version\":1,\"destinations\":[\(String(decoding: try encoder.encode(stray), as: UTF8.self))]}"
        try Data(body.utf8).write(to: store.fileURL)
        XCTAssertTrue(try store.load().isEmpty)
    }

    func testAnOlderFolderRecordWithoutTheNewFieldsIsAnEveryMarginFolder() throws {
        let json = #"{"id":"f1","name":"Vault","bookmark":"AQ==","linksNotes":true,"shape":"item","isEnabled":true}"#
        let folder = try JSONDecoder().decode(GrownNotesDestination.self, from: Data(json.utf8))
        XCTAssertFalse(folder.filedOnly)
        XCTAssertNil(folder.filingNote)
        XCTAssertTrue(folder.isEnabled)
    }

    // MARK: - Delivery reads only filed Margins

    private func makeStore() throws -> SQLiteSessionStore {
        let store = try SQLiteSessionStore(path: directory.appending(path: "library.sqlite").path)
        try store.saveItem(Item(id: "item-1", title: "Weekly product sync", mediaType: "text", text: "Opening. Middle. End.", externalReference: nil, status: "ready"))
        try store.saveSession(Session(
            id: "session-1", itemId: "item-1", createdAt: Date(timeIntervalSince1970: 1_777_000_000), status: "active",
            phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: "item-1",
            position: Position(charOffset: 5), completionPercent: 10, playbackRate: 1
        ))
        for (n, text) in ["TestFlight build 41 crashes on the share sheet", "Call the roofer about the gutter quote", "Drop the second consent screen"].enumerated() {
            try store.saveInterjection(Interjection(
                id: "ij-\(n + 1)", itemId: "item-1", sessionId: "session-1", targetType: .item, targetId: "item-1",
                createdAt: Date(timeIntervalSince1970: 1_777_000_100 + Double(n)), roughPercent: 10 + n,
                anchor: Anchor(anchorType: .text, startChar: 0, endChar: 7, anchorBefore: "", anchorAfter: " Middle."),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: text, cleanedTranscript: nil,
                displayText: text, status: "active", captureKind: .written
            ))
        }
        return store
    }

    func testAProjectFolderGathersOnlyItsFiledMarginsAndAnItemWithNoneComesBackEmpty() throws {
        let store = try makeStore()
        let all = try GrownNotesComposer.items(store: store)
        XCTAssertEqual(all.first?.margins.count, 3)

        let filed = try GrownNotesComposer.items(store: store, onlyMargins: ["session-1::ij-1", "session-1::ij-3"])
        XCTAssertEqual(filed.first?.margins.map(\.id), ["ij-1", "ij-3"])
        XCTAssertEqual(try GrownNotesComposer.items(store: store, onlyMargins: ["ij-1"]).first?.margins, [], "a bare Margin id names no Margin")
        XCTAssertEqual(filed.first?.title, "Weekly product sync")

        // An item with Margins but none filed here comes back empty, so the writer can take away its old note.
        let none = try GrownNotesComposer.items(store: store, onlyMargins: [])
        XCTAssertEqual(none.map(\.id), ["item-1"])
        XCTAssertEqual(none.first?.margins, [])
    }

    func testAFilingChangeRebuildsItsSessionOnTheNextPassNotTheRepairPass() throws {
        let store = try makeStore()
        var planner = MarginNotePassPlanner()
        let start = Date()
        let first = try planner.plan(store: store, targetKey: "project", now: start)
        planner.commit(first, noteIDs: [], keptEditIDs: [])
        // Age the rows so only the filing can make the next pass do anything.
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appending(path: "library.sqlite").path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "UPDATE records SET updated_at = '2020-01-01 00:00:00';", nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)

        let quiet = try planner.plan(store: store, targetKey: "project", now: start.addingTimeInterval(5))
        XCTAssertEqual(quiet.scope, .nothing)
        planner.commit(quiet, noteIDs: [], keptEditIDs: [])

        planner.noteChanges(inSessions: ["session-1"])
        let filed = try planner.plan(store: store, targetKey: "project", now: start.addingTimeInterval(10))
        XCTAssertEqual(filed.scope, .sessions(["session-1"]))
        planner.commit(filed, noteIDs: [], keptEditIDs: [])

        let after = try planner.plan(store: store, targetKey: "project", now: start.addingTimeInterval(15))
        XCTAssertEqual(after.scope, .nothing, "a committed pass forgets the filing change")
    }
}
