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
        // The audit's rows (#6636): a name with more words, a hedged "none", and a project whose name sits inside "None".
        let rows: [(String, String?)] = [
            ("Q3 planning project", "p-q3"), ("Q3 planning (1)", "p-q3"), ("Project: Q3 planning", "p-q3"),
            ("None of them; maybe 2", nil), ("Maybe 2", nil), ("I'd say 3 or so", nil), ("#3", "p-q3"), ("3)", "p-q3"),
            ("Answer: 3.", "p-q3"), ("Q3", nil), ("planning", nil),
        ]
        for (reply, expected) in rows {
            XCTAssertEqual(MarginProjectSuggestion.parse(reply, projects: projects), expected, "reply \(reply.debugDescription)")
        }
        let short = [MarginProjectSuggestion.Candidate(id: "p-no", name: "No"), MarginProjectSuggestion.Candidate(id: "p-one", name: "One")]
        for reply in ["None", "none.", "None of these", "0", "0. None"] {
            XCTAssertNil(MarginProjectSuggestion.parse(reply, projects: short), "reply \(reply.debugDescription)")
        }
        XCTAssertEqual(MarginProjectSuggestion.parse("One", projects: short), "p-one")
        XCTAssertEqual(MarginProjectSuggestion.parse("Project one", projects: short), "p-one")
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

    func testAProjectFolderGathersOnlyItsFiledMarginsAndSkipsAnItemWithNone() throws {
        let store = try makeStore()
        let all = try GrownNotesComposer.items(store: store)
        XCTAssertEqual(all.first?.margins.count, 3)

        let filed = try GrownNotesComposer.items(store: store, onlyMargins: ["session-1::ij-1", "session-1::ij-3"])
        XCTAssertEqual(filed.first?.margins.map(\.id), ["ij-1", "ij-3"])
        XCTAssertEqual(try GrownNotesComposer.items(store: store, onlyMargins: ["ij-1"]).map(\.id), [], "a bare Margin id names no Margin")
        XCTAssertEqual(filed.first?.title, "Weekly product sync")

        // An item with Margins but none filed here is left out, so its note is left as it was (Design rule 8).
        XCTAssertEqual(try GrownNotesComposer.items(store: store, onlyMargins: []).map(\.id), [])
    }

    /// The audit on #6636: on a cold launch a project's pass ran before `MarginFilings.json` was read, saw an empty book
    /// and deleted every project note the app had written. Here a real Library, a real filings file and the real writer
    /// go through a launch: the pass waits while the file is unread or unreadable, and the project's note is still there,
    /// byte for byte, afterwards.
    func testAProjectsNotesSurviveAColdLaunchBeforeAndWithoutTheFilingsFile() async throws {
        let store = try makeStore()
        let filingsURL = directory.appending(path: "MarginFilings.json")
        let notes = directory.appending(path: "House")
        let journal = directory.appending(path: "journal.json")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        var project = GrownNotesDestination(id: "p-house", name: "House", bookmark: Data(), notesSubfolder: nil, linksNotes: false, shape: .item)
        project.filedOnly = true

        // Before the launch: two Margins filed in House, saved, and the project's note written.
        var book = MarginFilingBook()
        _ = book.file(marginID: "session-1::ij-1", sessionID: "session-1", itemID: "item-1", in: "p-house")
        _ = book.file(marginID: "session-1::ij-3", sessionID: "session-1", itemID: "item-1", in: "p-house")
        try MarginFilingStore(fileURL: filingsURL).save(book)
        func pass(_ delivery: MarginProjectDelivery) async throws {
            guard case .write(let only) = delivery else { return }
            let items = try GrownNotesComposer.items(store: store, onlyMargins: only)
            try await GrownNotesWriter(journalURL: journal).deliver(
                items: items, destination: project, access: directory, notesFolder: notes, recreateFolder: false)
        }
        try await pass(MarginProjectDelivery.decide(book: book, bookRead: true, projectID: "p-house"))
        let note = notes.appending(path: "Weekly product sync.md")
        let written = try Data(contentsOf: note)
        let text = String(decoding: written, as: UTF8.self)
        XCTAssertTrue(text.contains("TestFlight build 41") && text.contains("second consent screen"))
        XCTAssertFalse(text.contains("roofer"), "a Margin not filed here stays out")

        // Cold launch: the app's book is empty until the file is read. The pass waits.
        let launching = MarginFilingBook()
        let early = MarginProjectDelivery.decide(book: launching, bookRead: false, projectID: "p-house")
        XCTAssertEqual(early, .wait)
        try await pass(early)
        XCTAssertEqual(try Data(contentsOf: note), written, "the note survives the pass before the filings are read")

        // Even a pass that did see the empty book would write nothing: the item is left out, its note as it was.
        try await pass(.write(only: launching.filedMarginIDs(project: "p-house")))
        XCTAssertEqual(try Data(contentsOf: note), written, "an empty book never takes a project's note away")

        // The file is read: the same note, unchanged.
        let loaded = try MarginFilingStore(fileURL: filingsURL).load()
        try await pass(MarginProjectDelivery.decide(book: loaded, bookRead: true, projectID: "p-house"))
        XCTAssertEqual(try Data(contentsOf: note), written)

        // A filings file that can't be read: load throws, the book is never read, and every pass waits.
        try Data("not json".utf8).write(to: filingsURL)
        XCTAssertThrowsError(try MarginFilingStore(fileURL: filingsURL).load())
        let unreadable = MarginProjectDelivery.decide(book: MarginFilingBook(), bookRead: false, projectID: "p-house")
        XCTAssertEqual(unreadable, .wait)
        try await pass(unreadable)
        XCTAssertEqual(try Data(contentsOf: note), written, "an unreadable filings file never costs the listener a note")
    }

    // MARK: - The bar keeps its place (#6478)

    private func bar(_ ids: [String]) -> MarginFilingBar {
        MarginFilingBar(marginIDs: ids, counts: [(name: "House", count: ids.count)])
    }

    func testAScreenWithNothingWaitingGetsNoBarThisVisit() {
        let hold = MarginFilingBarHold(appearing: nil, waiting: 1)
        XCTAssertEqual(hold.display(current: nil, waiting: 1), .none)
        XCTAssertEqual(hold.display(current: bar(["a", "b"]), waiting: 0), .none,
                       "a bar the model made due later, with no room kept, never pushes the rows down")
        XCTAssertEqual(MarginFilingBarHold(appearing: bar(["a", "b"]), waiting: 0).display(current: bar(["a", "b"]), waiting: 0),
                       .bar(bar(["a", "b"])), "the next visit shows it")
    }

    /// The Design's main flow: a meeting's Margins are opened while the phone is still suggesting. The room is kept
    /// from the start, says so, and becomes the bar when the suggestions are in (audit finding 3 on 6b28604).
    func testRoomIsKeptWhileTwoOrMoreShownMarginsWaitAndTheBarRisesIntoIt() {
        var hold = MarginFilingBarHold(appearing: nil, waiting: 3)
        XCTAssertEqual(hold.display(current: nil, waiting: 3), .finding(waiting: 3))
        XCTAssertEqual(hold.display(current: nil, waiting: 1), .finding(waiting: 1))
        XCTAssertEqual(hold.display(current: bar(["a", "b"]), waiting: 1), .bar(bar(["a", "b"])), "the bar takes the room")
        XCTAssertEqual(hold.display(current: nil, waiting: 0), .settled, "nothing to file: the room stays, saying so")
        hold.listenerFiledAll()
        XCTAssertEqual(hold.display(current: nil, waiting: 0), .none, "the listener's File all takes the room away")
        XCTAssertEqual(hold.display(current: bar(["d", "e"]), waiting: 2), .none, "and a later bar waits for the next visit")
    }

    func testWaitingCountsOnlyReadableUnansweredMargins() {
        var book = MarginFilingBook()
        book.recordSuggestion(marginID: "asked", sessionID: "s", itemID: "i", projectID: "p", projectsKey: "k")
        book.recordSuggestion(marginID: "askedOld", sessionID: "s", itemID: "i", projectID: nil, projectsKey: "old")
        _ = book.file(marginID: "filed", sessionID: "s", itemID: "i", in: "p")
        let shown = ["asked", "askedOld", "filed", "fresh", "noWords"]
        let askable: Set<String> = ["asked", "askedOld", "filed", "fresh"]
        XCTAssertEqual(book.waitingForSuggestion(shown, askable: askable, projectsKey: "k"), 2,
                       "a fresh Margin and one asked against older projects wait; answered, filed and wordless don't")
    }

    func testAnOlderMarginNeverShownIsNotAskedSoItNeverWaits() {
        let started = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(MarginFilingBook().willAsk(createdAt: started, shown: true), "nothing is asked before the first project")
        let book = MarginFilingBook(startedAt: started)
        XCTAssertTrue(book.willAsk(createdAt: started, shown: false), "a Margin made since the first project is asked")
        XCTAssertTrue(book.willAsk(createdAt: started.addingTimeInterval(60), shown: false))
        XCTAssertTrue(book.willAsk(createdAt: started.addingTimeInterval(-60), shown: true), "an older Margin once its chip shows")
        XCTAssertFalse(book.willAsk(createdAt: started.addingTimeInterval(-60), shown: false),
                       "an older Margin below the fold is never asked")
        // The audit's case: 40 older Margins, 6 drawn on screen. Only those 6 can wait, so the card can settle.
        let created = Dictionary(uniqueKeysWithValues: (0..<40).map { ("old\($0)", started.addingTimeInterval(-Double($0 + 1))) })
        let drawn = Set((0..<6).map { "old\($0)" })
        let ids = (0..<40).map { "old\($0)" }
        let askable = Set(ids.filter { book.willAsk(createdAt: created[$0]!, shown: drawn.contains($0)) })
        XCTAssertEqual(book.waitingForSuggestion(ids, askable: askable, projectsKey: "k"), 6)
    }

    func testProjectRowCountsOnlyMarginsStillInTheLibrary() {
        var book = MarginFilingBook()
        for id in ["a", "b", "c"] { _ = book.file(marginID: id, sessionID: "s", itemID: "i", in: "p") }
        XCTAssertEqual(book.filedCount(project: "p", live: nil), 3, "before the Library is read, the file's count")
        XCTAssertEqual(book.filedCount(project: "p", live: ["a", "c", "x"]), 2, "a deleted Margin is not counted")
        XCTAssertEqual(book.filedCount(project: "q", live: ["a"]), 0)
    }

    func testTheCountsLineFallsBackToProjectsCount() {
        XCTAssertEqual(MarginFilingWords.barCounts([(name: "A", count: 1), (name: "B", count: 2), (name: "C", count: 1)]), "3 projects")
        XCTAssertEqual(MarginFilingWords.barProjects(2), "2 projects")
        XCTAssertEqual(MarginFilingWords.barProjects(1), "1 project")
        XCTAssertEqual(MarginFilingWords.barShortTitle(count: 10), "File 10")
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

    // MARK: - One pass of asks (audit on d885302)

    /// The audit's case: the oldest Margin's words are in a language the model can't take, so every ask about it fails
    /// the same way. It is kept as none and the Margins after it still get their suggestions.
    @MainActor
    func testAMarginTheModelCanNeverAnswerIsKeptAsNoneAndTheNextIsStillAsked() async {
        var due = ["unsupported-language", "second", "third"]
        var asked: [String] = []
        var kept: [String: String?] = [:]
        let end = await MarginProjectSuggestion.runPass(
            next: { due.first },
            ask: { id in
                asked.append(id)
                return id == "unsupported-language" ? .unanswerable : .answered("house")
            },
            record: { id, project in
                kept[id] = .some(project)
                due.removeAll { $0 == id }
            })
        XCTAssertEqual(end, .nothingDue)
        XCTAssertEqual(asked, ["unsupported-language", "second", "third"], "each Margin is asked once")
        XCTAssertEqual(kept["unsupported-language"], .some(nil), "kept as none, so it is never asked again")
        XCTAssertEqual(kept["second"], .some("house"))
        XCTAssertEqual(kept["third"], .some("house"))
    }

    /// A fault of the moment keeps nothing and stops the pass, so the caller asks again later.
    @MainActor
    func testAMomentaryFailureKeepsNothingAndStopsThePass() async {
        var kept: [String] = []
        var asks = 0
        let end = await MarginProjectSuggestion.runPass(
            next: { "busy" },
            ask: { _ in asks += 1; return .momentaryFailure },
            record: { id, _ in kept.append(id) })
        XCTAssertEqual(end, .momentaryFailure)
        XCTAssertEqual(asks, 1)
        XCTAssertTrue(kept.isEmpty)
    }

    /// An answer given against a project list that changed meanwhile is dropped, and the pass goes on; the cap still holds.
    @MainActor
    func testAStaleAnswerIsDroppedAndThePassStopsAtItsCap() async {
        var kept = 0
        var asks = 0
        let end = await MarginProjectSuggestion.runPass(
            cap: 3,
            next: { "margin" },
            ask: { _ in asks += 1; return .projectsChanged },
            record: { _, _ in kept += 1 })
        XCTAssertEqual(end, .capReached)
        XCTAssertEqual(asks, 3)
        XCTAssertEqual(kept, 0)
    }

    func testTheRetryWaitDoublesUpToTenMinutes() {
        XCTAssertEqual(MarginProjectSuggestion.retryDelay(failuresInARow: 1), .seconds(30))
        XCTAssertEqual(MarginProjectSuggestion.retryDelay(failuresInARow: 2), .seconds(60))
        XCTAssertEqual(MarginProjectSuggestion.retryDelay(failuresInARow: 5), .seconds(480))
        XCTAssertEqual(MarginProjectSuggestion.retryDelay(failuresInARow: 6), .seconds(600))
        XCTAssertEqual(MarginProjectSuggestion.retryDelay(failuresInARow: 50), .seconds(600))
    }

    /// Audit on 19c0792: Margins due while the phone can't ask (Low Power Mode, heat, the model not ready) get a look
    /// again, so once it can, the Margins the card counts as waiting have a pass coming. Nothing due, or a phone that
    /// can ask (a pass runs), schedules none.
    func testMarginsDueWhileThePhoneCantAskAreLookedAtAgain() {
        XCTAssertEqual(MarginProjectSuggestion.recheckWhileUnable(somethingDue: true, phoneCanAsk: false), .seconds(60))
        XCTAssertNil(MarginProjectSuggestion.recheckWhileUnable(somethingDue: false, phoneCanAsk: false))
        XCTAssertNil(MarginProjectSuggestion.recheckWhileUnable(somethingDue: true, phoneCanAsk: true))
        XCTAssertNil(MarginProjectSuggestion.recheckWhileUnable(somethingDue: false, phoneCanAsk: true))
    }

    /// A phone that will never have the model keeps Margins due for good: its looks slow to one every ten minutes.
    func testLooksWhileThePhoneCantAskSlowToTenMinutes() {
        XCTAssertEqual(MarginProjectSuggestion.recheckWhileUnable(somethingDue: true, phoneCanAsk: false, looksInARow: 2), .seconds(120))
        XCTAssertEqual(MarginProjectSuggestion.recheckWhileUnable(somethingDue: true, phoneCanAsk: false, looksInARow: 4), .seconds(480))
        XCTAssertEqual(MarginProjectSuggestion.recheckWhileUnable(somethingDue: true, phoneCanAsk: false, looksInARow: 5), .seconds(600))
        XCTAssertEqual(MarginProjectSuggestion.recheckWhileUnable(somethingDue: true, phoneCanAsk: false, looksInARow: 99), .seconds(600))
    }
}
