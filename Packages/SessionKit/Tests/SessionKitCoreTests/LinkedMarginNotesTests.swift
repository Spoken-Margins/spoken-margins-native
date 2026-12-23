import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// "Link notes for Obsidian" (#4727) end to end on the host: a real SQLite Library, the real composer and the real
/// writer into a real folder, then every written file's links read back the way Obsidian resolves them.
final class LinkedMarginNotesTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!
    private var folder: URL { root.appending(path: "Vault/Spoken Margins") }
    private var journal: URL { root.appending(path: "journal.json") }
    private let destination = "dest-1"

    /// Finds the names it is told about, in the order they appear in the text.
    struct ListedNames: VaultNameFinding {
        var names: [String: VaultName.Kind]
        func names(in text: String) -> [VaultName] {
            names.compactMap { name, kind in text.range(of: name).map { ($0.lowerBound, VaultName(name, kind)) } }
                .sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private var finder = ListedNames(names: ["Ezra Klein": .person, "Ezra": .person, "Federal Reserve": .organization])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "linked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appending(path: "library.sqlite").path)
    }

    override func tearDown() {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Fixtures

    private func addItem(_ id: String, title: String, show: String? = nil, link: String? = nil, at seconds: TimeInterval = 0, completedAt: Date? = nil) throws {
        var item = Item(id: id, title: title, mediaType: "text", text: "Opening. Middle. End.", externalReference: link, status: "ready")
        item.showTitle = show
        item.createdAt = Date(timeIntervalSince1970: 1_700_000_000 + seconds)
        item.sourceCompletedAt = completedAt
        try store.saveItem(item)
        try store.saveSession(Session(
            id: "s-" + id, itemId: id, createdAt: Date(timeIntervalSince1970: 1_777_000_000), status: "active",
            phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: id,
            position: Position(charOffset: 5), completionPercent: 10, playbackRate: 1
        ))
    }

    private func addMargin(_ id: String, item: String, text: String?, kind: InterjectionCaptureKind = .written, percent: Int = 10) throws {
        try store.saveInterjection(Interjection(
            id: id, itemId: item, sessionId: "s-" + item, targetType: .item, targetId: item,
            createdAt: Date(timeIntervalSince1970: 1_777_000_100), roughPercent: percent,
            anchor: Anchor(anchorType: .text, startChar: percent, endChar: percent + 7, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: text == nil ? "pending" : "transcribed",
            transcript: text, cleanedTranscript: nil, displayText: text, status: "active", captureKind: kind
        ))
    }

    private func content(people: Bool = false, shape: MarginNotesShape = .eachMargin) -> MarginNoteContent {
        MarginNoteContent(shape: shape, itemNotesSince: shape == .itemOnCompletion ? .distantPast : nil, linksNotes: true, createsPersonNotes: people)
    }

    @discardableResult
    private func deliver(
        _ content: MarginNoteContent, writer: AutomaticMarginWriter? = nil, sessionIds: Set<String>? = nil, people: VaultPeople? = nil
    ) async throws -> (summary: MarginNoteDelivery.Summary, composed: MarginNoteComposer.Composed) {
        let writer = writer ?? AutomaticMarginWriter(journalURL: journal)
        var link: MarginNoteComposer.LinkInput?
        if content.linksNotes {
            let state = try await writer.linkState(folder: folder, destinationID: destination, scanFolder: true)
            link = .init(state: state, index: state.index ?? VaultNoteIndex(), people: people, nameFinder: finder)
        }
        let composed = try MarginNoteComposer.compose(store: store, sessionIds: sessionIds, content: content, link: link)
        let notes = composed.notes.map {
            AutomaticMarginWriter.Note(id: $0.id, markdown: $0.markdown, fileName: $0.fileName, nameStyle: $0.nameStyle, clash: $0.clash)
        }
        let result = try await writer.deliverReportingKeptEdits(notes, to: folder, destinationID: destination)
        return (result.summary, composed)
    }

    private func files() throws -> [String: String] {
        var out: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".md") {
            out[name] = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
        }
        return out
    }

    /// Every `[[target]]` in a note, as Obsidian reads it: the part before `|`, `#` or `^`.
    private func links(in text: String) -> [String] {
        var found: [String] = []
        var rest = Substring(text)
        while let open = rest.range(of: "[["), let close = rest[open.upperBound...].range(of: "]]") {
            let inner = rest[open.upperBound..<close.lowerBound]
            found.append(String(inner.split(whereSeparator: { "|#^".contains($0) }).first ?? ""))
            rest = rest[close.upperBound...]
        }
        return found
    }

    /// The Done-when graph: every link resolves to a file (case-insensitively, by name), every Margin note links to a
    /// source note, and every source note with a publisher links to it. `elsewhere` are the listener's own notes.
    private func assertGraph(elsewhere: Set<String> = [], file: StaticString = #filePath, line: UInt = #line) throws {
        let all = try files()
        var stems = Set(all.keys.map { VaultNoteNames.fileKey(String($0.dropLast(3))) })
        stems.formUnion(elsewhere.map(VaultNoteNames.fileKey))
        for (name, text) in all {
            for target in links(in: text) {
                XCTAssertTrue(stems.contains(VaultNoteNames.fileKey(target)), "\(name) links to missing [[\(target)]]", file: file, line: line)
            }
            XCTAssertFalse(name.hasPrefix("Margin-"), "no note named by a code: \(name)", file: file, line: line)
            if text.contains("\nmargin_id: ") {
                XCTAssertTrue(text.contains("\nparent: \"[["), "\(name) has no parent", file: file, line: line)
                XCTAssertTrue(text.contains("\nFrom [["), "\(name) has no inline link", file: file, line: line)
            }
        }
    }

    // MARK: - The folder

    /// #5603: someone else's paper never reaches the folder on a linked pass either: no Margin note, no source hub,
    /// and its Margins name nobody.
    func testAMarkedPaperIsLeftOutOfLinkedNotes() async throws {
        try addItem("own", title: "Rates and the Fed")
        try addMargin("m1", item: "own", text: "The Federal Reserve moved first.")
        try addItem("paper", title: "Student draft on markets", at: 10)
        try addMargin("m2", item: "paper", text: "Ezra Klein would disagree here.")
        var paper = try store.loadItem(id: "paper")
        paper.feedbackPaper = true
        try store.saveItem(paper)

        try await deliver(content(people: true))
        let all = try files()
        XCTAssertFalse(all.isEmpty, "the own item still gets its notes")
        for (name, text) in all {
            XCTAssertFalse(name.contains("Student draft") || text.contains("Student draft"), "\(name) carries the marked paper")
            XCTAssertFalse(text.contains("Ezra Klein would disagree"), "\(name) carries the marked paper's Margin")
        }
    }

    func testMarginsLinkToTheirSourceAndSourcesToTheirPublisher() async throws {
        try addItem("a", title: "Why rates stay high", show: "Hard Fork")
        try addItem("b", title: "A PDF from Files", at: 5)
        try addMargin("m1", item: "a", text: "Interesting point about rates.")
        try addMargin("m2", item: "a", text: "Ask Ezra Klein about this.", percent: 30)
        try addMargin("m3", item: "b", text: "Nice figure.")
        let result = try await deliver(content())
        XCTAssertEqual(result.summary.failures, [])
        let all = try files()
        XCTAssertEqual(Set(all.keys), [
            "Why rates stay high.md", "Hard Fork.md", "A PDF from Files.md",
            "Why rates stay high – Interesting point about rates.md", "Why rates stay high – Ask Ezra Klein about this.md",
            "A PDF from Files – Nice figure.md",
        ])
        let margin = try XCTUnwrap(all["Why rates stay high – Interesting point about rates.md"])
        XCTAssertTrue(margin.contains("parent: \"[[Why rates stay high]]\""))
        XCTAssertTrue(margin.contains("From [[Why rates stay high]] at 10% · [Open in Spoken Margins]("))
        XCTAssertTrue(margin.contains("Interesting point about rates. ^" + VaultNoteNames.blockID(marginID: "m1")))
        XCTAssertTrue(margin.contains("spoken_margins_note: \"s-a:m1\""))
        XCTAssertTrue(try XCTUnwrap(all["Why rates stay high.md"]).contains("publisher: \"[[Hard Fork]]\""))
        XCTAssertFalse(try XCTUnwrap(all["A PDF from Files.md"]).contains("publisher:"), "no publisher, no link")
        XCTAssertFalse(margin.contains("people:"), "people stay off until a note exists or is asked for")
        try assertGraph()
        let counted = result.composed.notes.filter(\.counts).map(\.id)
        XCTAssertEqual(Set(counted), ["s-a:m1", "s-a:m2", "s-b:m3"], "the status line counts Margins only")
    }

    func testDeliveringAgainAndAfterARelaunchChangesNothing() async throws {
        try addItem("a", title: "Source", show: "Show")
        try addMargin("m1", item: "a", text: "First thought.")
        try await deliver(content())
        let before = try files()
        try await deliver(content())
        try await deliver(content(), writer: AutomaticMarginWriter(journalURL: journal))
        XCTAssertEqual(try files(), before)
    }

    func testTwoMarginsWithTheSameWordsGetTwoFiles() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Yes.")
        try addMargin("m2", item: "a", text: "Yes!", percent: 20)
        try await deliver(content())
        try await deliver(content())
        let names = Set(try files().keys)
        XCTAssertTrue(names.contains("Source – Yes.md"))
        XCTAssertTrue(names.contains("Source – Yes 2.md"))
        XCTAssertEqual(names.count, 3)
    }

    func testASpokenMarginIsRenamedOnceItsWordsArrive() async throws {
        try addItem("a", title: "Episode")
        try addMargin("m1", item: "a", text: nil, kind: .audio, percent: 40)
        try await deliver(content())
        XCTAssertNotNil(try files()["Episode – Margin at 40%.md"])
        try addMargin("m1", item: "a", text: "Here is what I think.", kind: .audio, percent: 40)
        try await deliver(content())
        let names = Set(try files().keys)
        XCTAssertEqual(names, ["Episode.md", "Episode – Here is what I think.md"])
        try assertGraph()
    }

    func testAListenersFileWithTheSameNameIsNeverTouched() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Same words.")
        try "My own note".write(to: folder.appending(path: "Source – Same words.md"), atomically: true, encoding: .utf8)
        try await deliver(content())
        XCTAssertEqual(try files()["Source – Same words.md"], "My own note")
        XCTAssertNotNil(try files()["Source – Same words 2.md"])
    }

    func testAnExistingNoteIsLinkedAndNotWritten() async throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "Shows"), withIntermediateDirectories: true)
        try "---\naliases: [HF]\n---\nmine".write(to: folder.appending(path: "Shows/hard fork.md"), atomically: true, encoding: .utf8)
        try addItem("a", title: "Episode", show: "Hard Fork")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(content())
        XCTAssertNil(try files()["Hard Fork.md"], "no second note for the show")
        XCTAssertTrue(try XCTUnwrap(try files()["Episode.md"]).contains("publisher: \"[[hard fork]]\""), "linked by the note's own name")
        XCTAssertEqual(try String(contentsOf: folder.appending(path: "Shows/hard fork.md"), encoding: .utf8), "---\naliases: [HF]\n---\nmine")
        try assertGraph(elsewhere: ["hard fork"])
    }

    func testPeopleNotesNeedThreeMarginsAndTheSwitch() async throws {
        try addItem("a", title: "Episode")
        try addMargin("m1", item: "a", text: "Ezra Klein says so.")
        try addMargin("m2", item: "a", text: "Ezra again.", percent: 20)
        try addMargin("m3", item: "a", text: "More from Ezra Klein.", percent: 30)
        try addMargin("m4", item: "a", text: "The Federal Reserve moved.", percent: 40)
        let off = try await deliver(content(people: false))
        XCTAssertNil(try files()["Ezra Klein.md"])
        XCTAssertEqual(off.composed.people?.entries.first?.name, "Ezra Klein", "the full pass found and merged the names")
        try await deliver(content(people: true))
        let all = try files()
        let person = try XCTUnwrap(all["Ezra Klein.md"])
        XCTAssertTrue(person.contains("type: person"))
        XCTAssertTrue(person.contains("aliases: [\"Ezra\"]"))
        XCTAssertNil(all["Federal Reserve.md"], "one mention isn't enough")
        let again = try XCTUnwrap(all["Episode – Ezra again.md"])
        XCTAssertTrue(again.contains("people: [\"[[Ezra Klein]]\"]"))
        XCTAssertTrue(again.contains("About [[Ezra Klein]]"))
        try assertGraph()
    }

    /// Tags "Apple" as an organization in a Margin that says "company", and as a person otherwise, the way Apple's
    /// tagger can disagree with itself across Margins.
    struct AppleBothWays: VaultNameFinding {
        func names(in text: String) -> [VaultName] {
            text.contains("Apple") ? [VaultName("Apple", text.contains("company") ? .organization : .person)] : []
        }
    }

    func testANameTaggedAsBothKindsGetsOnePersonNoteWrittenOnce() async throws {
        finder = ListedNames(names: [:])
        try addItem("a", title: "Episode")
        for n in 1...3 {
            try addMargin("p\(n)", item: "a", text: "Apple said \(n).", percent: n * 10)
            try addMargin("o\(n)", item: "a", text: "The company Apple \(n).", percent: 40 + n * 10)
        }
        let writer = AutomaticMarginWriter(journalURL: journal)
        let link = { () async throws -> MarginNoteComposer.LinkInput in
            let state = try await writer.linkState(folder: self.folder, destinationID: self.destination, scanFolder: true)
            return .init(state: state, index: state.index ?? VaultNoteIndex(), nameFinder: AppleBothWays())
        }
        func compose() async throws -> [MarginNoteComposer.Note] {
            try MarginNoteComposer.compose(store: store, sessionIds: nil, content: content(people: true), link: try await link()).notes
        }
        func write(_ notes: [MarginNoteComposer.Note]) async throws {
            _ = try await writer.deliverReportingKeptEdits(notes.map {
                AutomaticMarginWriter.Note(id: $0.id, markdown: $0.markdown, fileName: $0.fileName, nameStyle: $0.nameStyle, clash: $0.clash)
            }, to: folder, destinationID: destination)
        }
        let first = try await compose()
        XCTAssertEqual(first.filter { $0.id == VaultHubNames.personNoteID("Apple") }.count, 1, "one note for the name, not one per kind")
        XCTAssertEqual(Set(first.map(\.id)).count, first.count, "no note id composed twice in one pass")
        try await write(first)
        let note = try XCTUnwrap(try files()["Apple.md"])
        XCTAssertTrue(note.contains("type: person"), "the person entry wins the tie: \(note)")
        let before = try files()
        let stamp = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "Apple.md").path)[.modificationDate] as? Date
        let second = try await compose()
        XCTAssertEqual(second.map(\.markdown), first.map(\.markdown), "the same notes each pass")
        try await write(second)
        XCTAssertEqual(try files(), before)
        let after = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "Apple.md").path)[.modificationDate] as? Date
        XCTAssertEqual(after, stamp, "the second pass doesn't write the person note again")
        try assertGraph()
    }

    func testAPartialPassUsesThePeopleFromTheLastFullPass() async throws {
        try addItem("a", title: "Episode")
        for n in 1...3 { try addMargin("m\(n)", item: "a", text: "Ezra Klein \(n).", percent: n * 10) }
        let full = try await deliver(content(people: true))
        try addMargin("m9", item: "a", text: "Ezra once more.", percent: 90)
        let partial = try await deliver(content(people: true), sessionIds: ["s-a"], people: full.composed.people)
        XCTAssertNil(partial.composed.people, "a partial pass doesn't look again")
        XCTAssertTrue(try XCTUnwrap(try files()["Episode – Ezra once more.md"]).contains("people: [\"[[Ezra Klein]]\"]"))
    }

    func testOneNotePerSourceHoldsTheMarginsWithBlockIDs() async throws {
        try addItem("a", title: "Essay", link: "https://www.example.com/essay", completedAt: Date(timeIntervalSince1970: 1_777_000_500))
        try addMargin("m1", item: "a", text: "First thought.")
        try addMargin("m2", item: "a", text: "Second thought.", percent: 50)
        try addItem("b", title: "Unfinished", at: 9)
        try addMargin("m3", item: "b", text: "Not yet.")
        let result = try await deliver(content(shape: .itemOnCompletion))
        let all = try files()
        XCTAssertEqual(Set(all.keys), ["Essay.md", "example.com.md"])
        let note = try XCTUnwrap(all["Essay.md"])
        XCTAssertTrue(note.contains("publisher: \"[[example.com]]\""))
        XCTAssertTrue(note.contains("First thought. ^" + VaultNoteNames.blockID(marginID: "m1")))
        XCTAssertTrue(note.contains("## Second thought\n\nAt 50% · [Open in Spoken Margins]("))
        XCTAssertLessThan(note.range(of: "First thought.")!.lowerBound, note.range(of: "Second thought.")!.lowerBound)
        XCTAssertEqual(result.composed.notes.filter(\.counts).map(\.id), ["item:a"])
        try assertGraph()
    }

    func testAnEmptyLibraryWritesNothing() async throws {
        let result = try await deliver(content(people: true))
        XCTAssertEqual(result.composed.notes.count, 0)
        XCTAssertEqual(try files(), [:])
    }

    // MARK: - Starting from a folder today's writer filled

    func testTurningLinkingOnRenamesTheAppsNotesAndKeepsEditedOnes() async throws {
        try addItem("a", title: "Source", show: "Show")
        try addMargin("m1", item: "a", text: "Left alone.")
        try addMargin("m2", item: "a", text: "Edited by me.", percent: 20)
        try await deliver(MarginNoteContent.standard)
        let plain = try files()
        XCTAssertEqual(plain.count, 2)
        XCTAssertTrue(plain.keys.allSatisfy { $0.hasPrefix("Margin-") })
        let editedName = try XCTUnwrap(plain.first { $0.value.contains("Edited by me.") }?.key)
        try "my edit".write(to: folder.appending(path: editedName), atomically: true, encoding: .utf8)

        let linked = try await deliver(content())
        let all = try files()
        XCTAssertEqual(Set(all.keys), ["Source.md", "Show.md", "Source – Left alone.md", editedName])
        XCTAssertEqual(all[editedName], "my edit")
        XCTAssertEqual(linked.summary.keptEdits, 1)
    }

    func testTurningLinkingOffKeepsTheReadableNames() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(content())
        try await deliver(MarginNoteContent.standard)
        let all = try files()
        let margin = try XCTUnwrap(all["Source – Thought.md"])
        XCTAssertFalse(margin.contains("parent:"), "plain contents again")
        XCTAssertFalse(all.keys.contains { $0.hasPrefix("Margin-") })
    }

    func testALostJournalMakesNoCopiesInEitherShape() async throws {
        try addItem("b", title: "Essay", show: "Show", completedAt: Date(timeIntervalSince1970: 1_777_000_500))
        try addMargin("m5", item: "b", text: "Held in the source note.")
        try await deliver(content(shape: .itemOnCompletion))
        let before = try files()
        try FileManager.default.removeItem(at: journal)
        try await deliver(content(shape: .itemOnCompletion))
        XCTAssertEqual(Set(try files().keys), Set(before.keys), "no `Essay (Show).md` copy")
    }

    func testAnEditedPlainSourceNoteStaysAndTheLinksStillResolve() async throws {
        try addItem("a", title: "Essay", show: "Show", completedAt: Date(timeIntervalSince1970: 1_777_000_500))
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(MarginNoteContent(shape: .itemOnCompletion, itemNotesSince: .distantPast))
        let plainName = try XCTUnwrap(try files().keys.first)
        try "my edit".write(to: folder.appending(path: plainName), atomically: true, encoding: .utf8)
        try await deliver(content())
        XCTAssertEqual(try files()[plainName], "my edit")
        try assertGraph()
    }

    func testStarredOnlyWritesNoPersonNoteNothingLinksTo() async throws {
        try addItem("a", title: "Episode")
        for n in 1...3 { try addMargin("m\(n)", item: "a", text: "Ezra Klein \(n).", percent: n * 10) }
        try await deliver(MarginNoteContent(scope: .starred, linksNotes: true, createsPersonNotes: true))
        XCTAssertNil(try files()["Ezra Klein.md"])
    }

    func testALostJournalMakesNoCopies() async throws {
        try addItem("a", title: "Source", show: "Show")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(content())
        let before = try files()
        try FileManager.default.removeItem(at: journal)
        try await deliver(content())
        XCTAssertEqual(Set(try files().keys), Set(before.keys))
    }

    func testARenameStoppedHalfwayFinishesOnTheNextPass() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(MarginNoteContent.standard)
        let oldName = try XCTUnwrap(try files().keys.first)
        let oldText = try XCTUnwrap(try files()[oldName])
        try await deliver(content())
        // Put the old copy back, as if the app had stopped before removing it, and mark it pending.
        try oldText.write(to: folder.appending(path: oldName), atomically: true, encoding: .utf8)
        var entries = try JSONDecoder().decode([String: AutomaticMarginWriter.Entry].self, from: Data(contentsOf: journal))
        let key = try XCTUnwrap(entries.keys.first { entries[$0]?.fileName == "Source – Thought.md" })
        entries[key]?.pendingDelete = oldName
        entries[key]?.pendingDeleteDigest = ListeningEdition.digest(oldText)
        try JSONEncoder().encode(entries).write(to: journal)
        try await deliver(content())
        XCTAssertNil(try files()[oldName])
    }

    // MARK: - A file the app can't read is never the app's (audit on 617fb92)

    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: name).path) }

    func testTurningLinkingOnNeverDeletesAnEditedNoteThatIsNoLongerUTF8() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(MarginNoteContent.standard)
        let plainName = try XCTUnwrap(try files().keys.first)
        // Saved as Windows-1252 on another computer: "café" with é as 0xE9, which isn't UTF-8.
        let edited = Data("my edit, caf".utf8) + Data([0xE9])
        try edited.write(to: folder.appending(path: plainName))
        let linked = try await deliver(content())
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: plainName)), edited, "the edited note is kept, byte for byte")
        XCTAssertEqual(linked.summary.keptEdits, 1)
        XCTAssertFalse(exists("Source – Thought.md"), "no linked copy beside the listener's edit")
        // A second pass changes nothing either.
        try await deliver(content())
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: plainName)), edited)
    }

    func testARenameFromTheAppsEarlierBytesLeavesNoCopy() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(MarginNoteContent.standard)
        let plainName = try XCTUnwrap(try files().keys.first)
        let oldText = try XCTUnwrap(try files()[plainName])
        // The file holds the app's write before last (iCloud restored it, or a write stopped after its journal entry).
        var entries = try JSONDecoder().decode([String: AutomaticMarginWriter.Entry].self, from: Data(contentsOf: journal))
        let key = try XCTUnwrap(entries.keys.first)
        entries[key]?.previous = ListeningEdition.digest(oldText)
        entries[key]?.intended = ListeningEdition.digest("a later write")
        try JSONEncoder().encode(entries).write(to: journal)
        try await deliver(content())
        XCTAssertEqual(Set(try files().keys), ["Source.md", "Source – Thought.md"], "the old Margin-… copy is gone")
        let after = try JSONDecoder().decode([String: AutomaticMarginWriter.Entry].self, from: Data(contentsOf: journal))
        XCTAssertNil(after[key]?.pendingDelete, "nothing left pending")
    }

    func testAPendingRemovalNeverDeletesAFileEditedSince() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(MarginNoteContent.standard)
        let oldName = try XCTUnwrap(try files().keys.first)
        let oldText = try XCTUnwrap(try files()[oldName])
        try await deliver(content())
        let edited = Data("edited, then cut off mid-character ".utf8) + Data([0xE2, 0x80])
        try edited.write(to: folder.appending(path: oldName))
        var entries = try JSONDecoder().decode([String: AutomaticMarginWriter.Entry].self, from: Data(contentsOf: journal))
        let key = try XCTUnwrap(entries.keys.first { entries[$0]?.fileName == "Source – Thought.md" })
        entries[key]?.pendingDelete = oldName
        entries[key]?.pendingDeleteDigest = ListeningEdition.digest(oldText)
        try JSONEncoder().encode(entries).write(to: journal)
        try await deliver(content())
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: oldName)), edited)
    }

    // MARK: - Notes iCloud hasn't downloaded

    func testAHubIsNeverWrittenOverANoteICloudHasNotDownloaded() async throws {
        try "".write(to: folder.appending(path: ".Show.md.icloud"), atomically: true, encoding: .utf8)
        try "".write(to: folder.appending(path: ".Ezra Klein.md.icloud"), atomically: true, encoding: .utf8)
        try addItem("a", title: "Episode", show: "Show")
        for n in 1...3 { try addMargin("m\(n)", item: "a", text: "Ezra Klein \(n).", percent: n * 10) }
        try await deliver(content(people: true))
        XCTAssertFalse(exists("Show.md"), "the publisher links to the listener's note")
        XCTAssertFalse(exists("Ezra Klein.md"), "the person links to the listener's note")
        XCTAssertTrue(exists(".Show.md.icloud") && exists(".Ezra Klein.md.icloud"))
        XCTAssertTrue(try XCTUnwrap(try files()["Episode.md"]).contains("publisher: \"[[Show]]\""))
        try assertGraph(elsewhere: ["Show", "Ezra Klein"])
    }

    func testAMarginNoteIsNotWrittenWhileICloudHoldsItUndownloaded() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(MarginNoteContent.standard)
        let name = try XCTUnwrap(try files().keys.first)
        // Evicted: perhaps holding an edit made on another device, which the app can't compare.
        try FileManager.default.moveItem(at: folder.appending(path: name), to: folder.appending(path: ".\(name).icloud"))
        do {
            try await deliver(MarginNoteContent.standard)
            XCTFail("the pass says the note is waiting for iCloud")
        } catch {
            XCTAssertTrue("\(error)".contains("waiting for iCloud"), "\(error)")
        }
        XCTAssertFalse(exists(name), "nothing written beside the placeholder")
    }

    func testARenameWaitsWhileICloudHoldsTheAppsOldCopyUndownloaded() async throws {
        try addItem("a", title: "Source")
        try addMargin("m1", item: "a", text: "Thought.")
        try await deliver(MarginNoteContent.standard)
        let name = try XCTUnwrap(try files().keys.first)
        try FileManager.default.moveItem(at: folder.appending(path: name), to: folder.appending(path: ".\(name).icloud"))
        do {
            try await deliver(content())
            XCTFail("the pass says the old copy is waiting for iCloud")
        } catch {
            XCTAssertTrue("\(error)".contains("waiting for iCloud"), "\(error)")
        }
        XCTAssertFalse(exists("Source – Thought.md"), "no linked copy that would sit beside the old one once it downloads")
        // Once downloaded, the rename goes ahead and leaves one note.
        try FileManager.default.moveItem(at: folder.appending(path: ".\(name).icloud"), to: folder.appending(path: name))
        try await deliver(content())
        XCTAssertEqual(Set(try files().keys), ["Source.md", "Source – Thought.md"])
    }
}
