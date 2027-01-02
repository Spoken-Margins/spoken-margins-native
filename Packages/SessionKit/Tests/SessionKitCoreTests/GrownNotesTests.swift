import Foundation
import XCTest
@testable import SessionKit

/// "Grow your notes" (#6004): the notes' names and contents, the folder rules, and the writer's rules on real folders.
final class GrownNotesTests: XCTestCase {
    // MARK: Fixtures

    var root: URL!
    var folder: URL!
    var journal: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("grown-" + UUID().uuidString)
        folder = root.appendingPathComponent("My Vault/Spoken Margins")
        journal = root.appendingPathComponent("support/GrownNotesJournal.json")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("My Vault"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func margin(_ id: String, _ words: String?, ms: Int? = 754_000, onSource: Bool = true, hasPlace: Bool = true, before: String = "") -> GrownMargin {
        GrownMargin(id: id, sessionId: "s1", words: words, hasPlace: hasPlace, mediaTimeMs: ms, roughPercent: 40, onSource: onSource, contextBefore: before)
    }

    func item(_ margins: [GrownMargin], title: String = "The Quiet Engine", publisher: String? = "Harbor Review") -> GrownItem {
        GrownItem(id: "item-1", title: title, source: "https://example.com/quiet-engine", publisher: publisher, margins: margins)
    }

    func destination(shape: GrownNotesShape = .item, links: Bool = true) -> GrownNotesDestination {
        GrownNotesDestination(
            id: "dest-1", name: "My Vault", bookmark: Data(), notesSubfolder: "My Vault/Spoken Margins", linksNotes: links,
            vaultName: "My Vault", pathInVault: "Spoken Margins", shape: shape
        )
    }

    @discardableResult
    func deliver(_ item: GrownItem, _ destination: GrownNotesDestination? = nil, writer: GrownNotesWriter? = nil, recreate: Bool = false) async throws -> GrownNotesWriter.Report {
        let writer = writer ?? GrownNotesWriter(journalURL: journal)
        return try await writer.deliver(items: [item], destination: destination ?? self.destination(), access: root, notesFolder: folder, recreateFolder: recreate)
    }

    func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    func read(_ name: String) throws -> String { try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }

    // MARK: The note

    func testItemNoteHasWordsFirstThenPlaceLinkAndBlockID() {
        let m = margin("m1", "Idle time is not wasted time. My garden does this every winter.")
        let text = GrownNote.itemNote(item: item([m]), margins: [m], linksNotes: true)
        let link = MarginDeepLink(sessionId: "s1", marginId: "m1").url.absoluteString
        XCTAssertEqual(text, """
        ---
        source: "https://example.com/quiet-engine"
        tags: [spoken-margins]
        spoken_margins_note: "grown:item:item-1"
        ---

        Idle time is not wasted time. My garden does this every winter.
        [12:34](\(link)) ^\(VaultNoteNames.blockID(marginID: "m1"))

        From [[Harbor Review]]

        """)
    }

    func testLinksOffWritesPlainNamesAndNoBlockIDs() {
        let m = margin("m1", "A thought")
        let text = GrownNote.itemNote(item: item([m]), margins: [m], linksNotes: false)
        XCTAssertFalse(text.contains("[["))
        XCTAssertFalse(text.contains(" ^m-"))
        XCTAssertTrue(text.contains("From Harbor Review"))
        XCTAssertTrue(text.contains("spoken_margins_note:"), "the writer id stays, so a lost record can find its own file")
    }

    func testNoWordsNoPlaceAndAIReplyLines() {
        let none = margin("m1", nil)
        let text = GrownNote.itemNote(item: item([none]), margins: [none], linksNotes: true)
        XCTAssertTrue(text.contains("[Hear this Margin, 12:34]("))
        XCTAssertEqual(margin("m2", "x", hasPlace: false).placeText, "No place saved")
        XCTAssertEqual(margin("m3", "x", onSource: false).placeText, "On an AI reply")
        XCTAssertEqual(margin("m4", "x", ms: nil).placeText, "40%")
        XCTAssertEqual(GrownNote.hearLine(margin("m5", nil, onSource: false)), "Hear this Margin, on an AI reply")
    }

    func testPreviewIsDrawnFromTheSameValues() {
        let m = margin("m1", "  Words  ")
        let preview = GrownNote.preview(item: item([m]), margin: m)
        XCTAssertEqual(preview, GrownNotePreview(title: "The Quiet Engine", words: "Words", hasWords: true, place: "12:34", from: "From Harbor Review"))
        XCTAssertNil(GrownNote.preview(item: item([m], publisher: nil), margin: m).from)
        XCTAssertEqual(GrownNote.preview(item: item([m]), margin: margin("m2", nil)).words, "Hear this Margin, 12:34")
    }

    func testNamesTable() {
        XCTAssertEqual(GrownNote.itemStem(title: "The Quiet Engine"), "The Quiet Engine")
        XCTAssertEqual(GrownNote.itemStem(title: ""), "Untitled")
        XCTAssertEqual(GrownNote.itemStem(title: "   "), "Untitled")
        XCTAssertEqual(GrownNote.itemStem(title: "AC/DC: Live | Loud"), "AC DC Live Loud")
        XCTAssertEqual(GrownNote.itemStem(title: "東京の夜"), "東京の夜")
        XCTAssertLessThanOrEqual(GrownNote.itemStem(title: String(repeating: "word ", count: 100)).utf8.count, 180)
        // A name that dropped characters gets a title property; one that didn't, doesn't.
        let m = margin("m1", "x")
        XCTAssertTrue(GrownNote.itemNote(item: item([m], title: "AC/DC"), margins: [m], linksNotes: true).contains("title: \"AC/DC\""))
        XCTAssertFalse(GrownNote.itemNote(item: item([m]), margins: [m], linksNotes: true).contains("title:"))
        XCTAssertEqual(GrownNote.marginStem(title: "The Quiet Engine", margin: margin("m1", "Idle time is not wasted time.")).stem,
                       "The Quiet Engine – Idle time is not wasted time")
        XCTAssertEqual(GrownNote.marginStem(title: "The Quiet Engine", margin: margin("m1", nil)).stem, "The Quiet Engine – Margin at 12m34s")
        XCTAssertEqual(GrownNote.moreStem(title: "The Quiet Engine", n: 2), "The Quiet Engine – more 2")
        // #5551: the names older notes are renamed to.
        XCTAssertEqual(GrownNote.itemStem(title: "صوت البحر"), "صوت البحر")
        XCTAssertEqual(GrownNote.itemStem(title: "Waves 🌊"), "Waves 🌊")
        XCTAssertEqual(GrownNote.itemStem(title: "Cafe\u{301}"), "Café")
        XCTAssertEqual(GrownNote.itemStem(title: "Cafe\u{301}").unicodeScalars.count, 4, "NFD in, NFC out")
        let long = GrownNote.marginStem(title: String(repeating: "Tides ", count: 50), margin: margin("m1", String(repeating: "word ", count: 60)))
        XCTAssertLessThanOrEqual((long.stem + " 500.md").utf8.count, 255)
    }

    func testMarginNoteHasFromLineAndContextQuote() {
        let m = margin("m1", "Idle time", before: "Engines rest\nbetween strokes.")
        let text = GrownNote.marginNote(item: item([m]), margin: m, linksNotes: true, includesContext: true)
        XCTAssertTrue(text.contains("Idle time\nFrom [[The Quiet Engine]] at [12:34]("))
        XCTAssertTrue(text.contains("> Engines rest between strokes."))
        XCTAssertFalse(GrownNote.marginNote(item: item([m]), margin: m, linksNotes: true, includesContext: false).contains("> "))
    }

    func testObsidianLinkIsPercentEncoded() {
        let url = GrownNote.obsidianURL(vault: "My Vault & Co", pathInVault: "Spoken Margins/The Quiet Engine.md")
        XCTAssertEqual(url?.absoluteString, "obsidian://open?vault=My%20Vault%20%26%20Co&file=Spoken%20Margins%2FThe%20Quiet%20Engine")
        XCTAssertEqual(GrownNote.obsidianURL(vault: "V", pathInVault: nil)?.absoluteString, "obsidian://open?vault=V")
        XCTAssertEqual(destination().obsidianURL(fileName: "A.md")?.absoluteString, "obsidian://open?vault=My%20Vault&file=Spoken%20Margins%2FA")
        var unknown = destination()
        unknown.vaultName = nil
        XCTAssertEqual(unknown.obsidianURL(fileName: "A.md")?.absoluteString, "obsidian://open", "an unknown vault just opens Obsidian")
    }

    // MARK: Where files go

    func makeVault(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
    }

    func testNotesPlaceTable() throws {
        let vault = root.appendingPathComponent("My Vault")
        try makeVault(vault)
        XCTAssertEqual(NotesPlace.resolve(picked: vault, route: .anotherFolder),
                       .place(NotesPlace(notesSubfolder: "Spoken Margins", linksNotes: true, vaultName: "My Vault", pathInVault: "Spoken Margins")))
        // A folder holding one vault: that vault.
        XCTAssertEqual(NotesPlace.resolve(picked: root, route: .obsidian),
                       .place(NotesPlace(notesSubfolder: "My Vault/Spoken Margins", linksNotes: true, vaultName: "My Vault", pathInVault: "Spoken Margins")))
        // Two vaults: ask, then resolve with the choice.
        try makeVault(root.appendingPathComponent("Work"))
        XCTAssertEqual(NotesPlace.resolve(picked: root, route: .obsidian), .chooseVault(["My Vault", "Work"]))
        XCTAssertEqual(NotesPlace.resolve(picked: root, route: .obsidian, chosenVault: "Work"),
                       .place(NotesPlace(notesSubfolder: "Work/Spoken Margins", linksNotes: true, vaultName: "Work", pathInVault: "Spoken Margins")))
        // Inside a vault: write there directly, named from the vault.
        let inside = vault.appendingPathComponent("Reading/Podcasts")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        XCTAssertEqual(NotesPlace.resolve(picked: inside, route: .obsidian),
                       .place(NotesPlace(notesSubfolder: nil, linksNotes: true, vaultName: "My Vault", pathInVault: "Reading/Podcasts")))
        // Another folder: empty → directly; not empty → "Spoken Margins" inside; already that name → directly. Links off.
        let empty = root.appendingPathComponent("Empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data().write(to: empty.appendingPathComponent(".DS_Store"))
        XCTAssertEqual(NotesPlace.resolve(picked: empty, route: .anotherFolder),
                       .place(NotesPlace(notesSubfolder: nil, linksNotes: false, vaultName: nil, pathInVault: nil)))
        try Data("x".utf8).write(to: empty.appendingPathComponent("todo.txt"))
        XCTAssertEqual(NotesPlace.resolve(picked: empty, route: .anotherFolder),
                       .place(NotesPlace(notesSubfolder: "Spoken Margins", linksNotes: false, vaultName: nil, pathInVault: nil)))
        let named = root.appendingPathComponent("Spoken Margins")
        try FileManager.default.createDirectory(at: named, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: named.appendingPathComponent("old.md"))
        XCTAssertEqual(NotesPlace.resolve(picked: named, route: .anotherFolder),
                       .place(NotesPlace(notesSubfolder: nil, linksNotes: false, vaultName: nil, pathInVault: nil)))
    }

    func testVaultNameFromObsidiansDocumentsPath() {
        let parts = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/iCloud~md~obsidian/Documents/SM Cloud/Inbox").pathComponents
        XCTAssertEqual(NotesPlace.vaultFromPath(parts)?.vault, "SM Cloud")
        XCTAssertEqual(NotesPlace.vaultFromPath(parts)?.path, "Inbox")
        XCTAssertNil(NotesPlace.vaultFromPath(URL(fileURLWithPath: "/Users/me/Notes").pathComponents))
        XCTAssertNil(NotesPlace.vaultFromPath(URL(fileURLWithPath: "/Users/me/My Obsidian Notes/Documents/X").pathComponents))
        XCTAssertNil(NotesPlace.vaultFromPath(URL(fileURLWithPath: "/Users/me/Obsidian/Vault").pathComponents))
    }

    // MARK: The writer

    func testFirstNoteThenItGrowsInListeningOrder() async throws {
        let first = margin("m2", "Second thought", ms: 600_000)
        let report = try await deliver(item([first]))
        XCTAssertEqual(files(), ["The Quiet Engine.md"])
        XCTAssertEqual(report.fileByMargin["s1::m2"], "The Quiet Engine.md")
        // An earlier place recorded later goes in order.
        let earlier = margin("m1", "First thought", ms: 60_000)
        try await deliver(item([earlier, first]))
        XCTAssertEqual(files(), ["The Quiet Engine.md"])
        let text = try read("The Quiet Engine.md")
        XCTAssertLessThan(text.range(of: "First thought")!.lowerBound, text.range(of: "Second thought")!.lowerBound)
        // A restarted writer over the same record writes the same bytes.
        let before = try read("The Quiet Engine.md")
        let again = try await deliver(item([earlier, first]), writer: GrownNotesWriter(journalURL: journal))
        XCTAssertEqual(try read("The Quiet Engine.md"), before)
        XCTAssertEqual(again.saved, 1)
    }

    func testWordsArrivingReplaceTheHearLine() async throws {
        try await deliver(item([margin("m1", nil)]))
        XCTAssertTrue(try read("The Quiet Engine.md").contains("Hear this Margin"))
        try await deliver(item([margin("m1", "Now with words")]))
        let text = try read("The Quiet Engine.md")
        XCTAssertFalse(text.contains("Hear this Margin"))
        XCTAssertTrue(text.contains("Now with words"))
    }

    func testEditedNoteIsClosedAndLaterMarginsGoToMore() async throws {
        let m1 = margin("m1", "One")
        try await deliver(item([m1]))
        let note = folder.appendingPathComponent("The Quiet Engine.md")
        let edited = try read("The Quiet Engine.md") + "\nMy own line\n"
        try Data(edited.utf8).write(to: note)
        let m2 = margin("m2", "Two", ms: 800_000)
        let report = try await deliver(item([m1, m2]))
        XCTAssertEqual(report.closedThisPass, 1)
        XCTAssertEqual(try read("The Quiet Engine.md"), edited, "an edited note is never written again")
        XCTAssertEqual(files(), ["The Quiet Engine – more.md", "The Quiet Engine.md"])
        let more = try read("The Quiet Engine – more.md")
        XCTAssertTrue(more.contains("Two"))
        XCTAssertFalse(more.contains("One"), "the Margin the edited note holds stays there only")
        XCTAssertTrue(more.contains("More from [[The Quiet Engine]]"))
        XCTAssertEqual(GrownNotesWriter.closedSentence(report.closedTotal), "1 note you changed was left as is. New Margins go in a note beside it.")
        // Edited twice: "– more 2".
        try Data((more + "mine").utf8).write(to: folder.appendingPathComponent("The Quiet Engine – more.md"))
        try await deliver(item([m1, m2, margin("m3", "Three", ms: 900_000)]))
        XCTAssertTrue(files().contains("The Quiet Engine – more 2.md"))
        XCTAssertTrue(try read("The Quiet Engine – more 2.md").contains("Three"))
    }

    func testDeletedOrMovedNoteIsNeverRecreated() async throws {
        let m1 = margin("m1", "One")
        try await deliver(item([m1]))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("The Quiet Engine.md"))
        try await deliver(item([m1, margin("m2", "Two", ms: 900_000)]))
        XCTAssertEqual(files(), ["The Quiet Engine – more.md"])
        XCTAssertFalse(try read("The Quiet Engine – more.md").contains("One"))
    }

    func testPlaceholderInAClosedNoteMovesOnWhenItsWordsArrive() async throws {
        try await deliver(item([margin("m1", nil)]))
        let note = folder.appendingPathComponent("The Quiet Engine.md")
        try Data((try read("The Quiet Engine.md") + "edit").utf8).write(to: note)
        try await deliver(item([margin("m1", "Words came")]))
        XCTAssertTrue(try read("The Quiet Engine – more.md").contains("Words came"))
        XCTAssertTrue(try read("The Quiet Engine.md").contains("Hear this Margin"), "its link stays in the first")
    }

    func testClashWithTheListenersFileTakesSuffix() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("my note".utf8).write(to: folder.appendingPathComponent("The Quiet Engine.md"))
        try await deliver(item([margin("m1", "One")]))
        XCTAssertEqual(try read("The Quiet Engine.md"), "my note")
        XCTAssertTrue(try read("The Quiet Engine 2.md").contains("One"))
    }

    func testMissingNotesFolderWritesNothingUntilTryAgain() async throws {
        try await deliver(item([margin("m1", "One")]))
        try FileManager.default.removeItem(at: folder)
        let report = try await deliver(item([margin("m1", "One"), margin("m2", "Two", ms: 900_000)]))
        XCTAssertTrue(report.folderMissing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try await deliver(item([margin("m1", "One"), margin("m2", "Two", ms: 900_000)]), recreate: true)
        // The first note is gone with the folder: it was the listener's to delete, so later Margins go beside it.
        XCTAssertEqual(files(), ["The Quiet Engine – more.md"])
    }

    func testHalfFinishedWriteFinishesWithNoCopy() async throws {
        let m1 = margin("m1", "One")
        try await deliver(item([m1]))
        let old = try read("The Quiet Engine.md")
        // The record says "about to write two", but the file still holds the old bytes: they are the app's (`previous`).
        try await deliver(item([m1, margin("m2", "Two", ms: 900_000)]))
        try Data(old.utf8).write(to: folder.appendingPathComponent("The Quiet Engine.md"))
        let report = try await deliver(item([m1, margin("m2", "Two", ms: 900_000)]))
        XCTAssertEqual(report.closedThisPass, 0)
        XCTAssertEqual(files(), ["The Quiet Engine.md"])
        XCTAssertTrue(try read("The Quiet Engine.md").contains("Two"))
    }

    func testLostRecordAdoptsTheAppsFilesWithoutCopies() async throws {
        let m1 = margin("m1", "One")
        try await deliver(item([m1]))
        try FileManager.default.removeItem(at: journal)
        let writer = GrownNotesWriter(journalURL: journal)
        try await writer.adopt(notesFolder: folder, access: root, destinationID: "dest-1")
        try await deliver(item([m1, margin("m2", "Two", ms: 900_000)]), writer: writer)
        XCTAssertEqual(files(), ["The Quiet Engine – more.md", "The Quiet Engine.md"])
        XCTAssertFalse(try read("The Quiet Engine – more.md").contains("One"))
    }

    func testNotePerMarginWritesSourceNoteThenPerItemFillsIt() async throws {
        let m1 = margin("m1", "Idle time")
        try await deliver(item([m1]), destination(shape: .margin))
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md", "The Quiet Engine.md"])
        let source = try read("The Quiet Engine.md")
        XCTAssertTrue(source.contains("From [[Harbor Review]]"))
        XCTAssertFalse(source.contains("\nIdle time\n"))
        XCTAssertTrue(source.contains("- [[The Quiet Engine – Idle time|Idle time]] · 12:34"))
        // Switching to a note per item: m1 stays in its note; the source note is filled in, not copied.
        try await deliver(item([m1, margin("m2", "Later", ms: 900_000)]), destination(shape: .item))
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md", "The Quiet Engine.md"])
        let filled = try read("The Quiet Engine.md")
        XCTAssertTrue(filled.contains("Later"))
        XCTAssertFalse(filled.contains("\nIdle time\n"))
    }

    func testNotePerMarginWithLinksOffWritesNoSourceNote() async throws {
        try await deliver(item([margin("m1", "Idle time")]), destination(shape: .margin, links: false))
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md"])
    }

    func testPlaceNamedMarginNoteIsRenamedOnceWhenWordsArrive() async throws {
        try await deliver(item([margin("m1", nil)]), destination(shape: .margin))
        XCTAssertTrue(files().contains("The Quiet Engine – Margin at 12m34s.md"))
        try await deliver(item([margin("m1", "Idle time")]), destination(shape: .margin))
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md", "The Quiet Engine.md"])
    }

    func testFirstChoiceOfNotePerMarginTurnsTheUnchangedItemNoteIntoTheSourceNote() async throws {
        let m1 = margin("m1", "Idle time")
        try await deliver(item([m1]))
        let writer = GrownNotesWriter(journalURL: journal)
        try await writer.applyFirstChoice(.margin, destination: destination(shape: .margin), access: root, notesFolder: folder)
        try await deliver(item([m1]), destination(shape: .margin), writer: writer)
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md", "The Quiet Engine.md"])
        // The item note no longer holds the Margin's words as a paragraph, only its line in the list (#5552).
        XCTAssertTrue(try read("The Quiet Engine.md").contains("- [[The Quiet Engine – Idle time|Idle time]] · 12:34"))
        XCTAssertFalse(try read("The Quiet Engine.md").contains("\nIdle time\n"))
    }

    func testFirstChoiceWithLinksOffRemovesTheUnchangedItemNote() async throws {
        let m1 = margin("m1", "Idle time")
        try await deliver(item([m1]), destination(links: false))
        let writer = GrownNotesWriter(journalURL: journal)
        try await writer.applyFirstChoice(.margin, destination: destination(shape: .margin, links: false), access: root, notesFolder: folder)
        try await deliver(item([m1]), destination(shape: .margin, links: false), writer: writer)
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md"])
    }

    func testFirstChoiceLeavesAnEditedItemNoteHoldingTheFirstMargin() async throws {
        let m1 = margin("m1", "Idle time")
        try await deliver(item([m1]))
        try Data((try read("The Quiet Engine.md") + "x").utf8).write(to: folder.appendingPathComponent("The Quiet Engine.md"))
        let writer = GrownNotesWriter(journalURL: journal)
        try await writer.applyFirstChoice(.margin, destination: destination(shape: .margin), access: root, notesFolder: folder)
        try await deliver(item([m1]), destination(shape: .margin), writer: writer)
        XCTAssertEqual(files(), ["The Quiet Engine.md"], "no Margin note for the Margin the edited note holds")
    }

    func testDeletedLastMarginLeavesTheNoteAlone() async throws {
        try await deliver(item([margin("m1", "One")]))
        let before = try read("The Quiet Engine.md")
        try await deliver(item([]))
        XCTAssertEqual(try read("The Quiet Engine.md"), before)
    }

    /// A project (#6061, Design rule 8): a Margin moved out of an open note is taken out of it, and when the item has no
    /// filed Margin left (the composer then returns nothing for it) the note is left as it was, edited or not.
    func testAProjectsNoteIsLeftAsItWasWhenItsLastMarginMovesAway() async throws {
        var project = destination()
        project.filedOnly = true
        try await deliver(item([margin("m1", "One"), margin("m2", "Two", ms: 800_000)]), project)
        try await deliver(item([margin("m2", "Two", ms: 800_000)]), project)
        let before = try read("The Quiet Engine.md")
        XCTAssertFalse(before.contains("One"), "a moved Margin leaves the open note")
        XCTAssertTrue(before.contains("Two"))

        let writer = GrownNotesWriter(journalURL: journal)
        try await writer.deliver(items: [], destination: project, access: root, notesFolder: folder, recreateFolder: false)
        XCTAssertEqual(files(), ["The Quiet Engine.md"])
        XCTAssertEqual(try read("The Quiet Engine.md"), before, "the note whose only Margin moved away is left as it was")
    }

    func testForgetStartsAfresh() async throws {
        try await deliver(item([margin("m1", "One")]))
        let writer = GrownNotesWriter(journalURL: journal)
        let wrote = try await writer.hasWritten(destinationID: "dest-1")
        XCTAssertTrue(wrote)
        try await writer.forget(destinationID: "dest-1")
        let after = try await writer.hasWritten(destinationID: "dest-1")
        XCTAssertFalse(after)
    }

    func testSourceNoteLinksToTheListenersNoteOfTheSameNameInsteadOfTakingASuffix() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("my own note".utf8).write(to: folder.appendingPathComponent("The Quiet Engine.md"))
        try await deliver(item([margin("m1", "Idle time")]), destination(shape: .margin))
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md", "The Quiet Engine.md"])
        XCTAssertEqual(try read("The Quiet Engine.md"), "my own note")
        XCTAssertTrue(try read("The Quiet Engine – Idle time.md").contains("[[The Quiet Engine]]"))
    }

    func testClosedPlaceholderMarginNoteSendsItsWordsToALaterNote() async throws {
        try await deliver(item([margin("m1", nil)]), destination(shape: .margin))
        let placeholder = "The Quiet Engine – Margin at 12m34s.md"
        try Data((try read(placeholder) + "mine").utf8).write(to: folder.appendingPathComponent(placeholder))
        try await deliver(item([margin("m1", "Idle time")]), destination(shape: .margin))
        XCTAssertTrue(files().contains("The Quiet Engine – Idle time.md"), "the words reach the vault")
        XCTAssertTrue(try read(placeholder).hasSuffix("mine"), "the edited note is left as it is")
    }

    func testFolderRemovedAndAddedAgainMakesNoCopy() async throws {
        let m1 = margin("m1", "One")
        try await deliver(item([m1]))
        var again = destination()
        again.id = "dest-2"
        try await deliver(item([m1, margin("m2", "Two", ms: 900_000)]), again)
        XCTAssertEqual(files(), ["The Quiet Engine – more.md", "The Quiet Engine.md"])
        XCTAssertFalse(try read("The Quiet Engine – more.md").contains("One"), "Margin one stays only in its first note")
    }

    func testFolderAddedAgainAsANotePerMarginMakesNoCopy() async throws {
        let margins = [margin("m1", "One"), margin("m2", "Two", ms: 900_000)]
        try await deliver(item(margins))
        var again = destination(shape: .margin)
        again.id = "dest-2"
        // The source note comes first in the plan and is adopted; the Margin notes planned beside it must not be written.
        try await deliver(item(margins), again)
        XCTAssertEqual(files(), ["The Quiet Engine.md"])
        try await deliver(item(margins), again)
        XCTAssertEqual(files(), ["The Quiet Engine.md"])
    }

    // MARK: Screen 1's paper

    func testPaperFollowsTheMarginsStatusAndWordsOnly() {
        let pending = Interjection(
            id: "m1", itemId: "item-1", sessionId: "s1", targetType: .item, targetId: "item-1", createdAt: Date(timeIntervalSince1970: 1),
            roughPercent: 40, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 4, anchorBefore: "", anchorAfter: ""),
            audioPath: "m1.m4a", audioStatus: "complete", transcriptionStatus: "pending", transcript: nil, cleanedTranscript: nil,
            displayText: nil, status: "active"
        )
        XCTAssertFalse(GrownNote.paperChanged(from: pending, to: pending))
        var failed = pending
        failed.transcriptionStatus = "failed"
        XCTAssertTrue(GrownNote.paperChanged(from: pending, to: failed), "a failed transcription brings Turn it into text")
        var heard = failed
        heard.transcriptionStatus = "complete"
        heard.transcript = "Idle time is not wasted time"
        XCTAssertTrue(GrownNote.paperChanged(from: failed, to: heard), "words after Turn it into text replace Hear this Margin")
        var tidied = heard
        tidied.cleanedTranscript = "Idle time isn't wasted time."
        XCTAssertTrue(GrownNote.paperChanged(from: heard, to: tidied))
        var typed = pending
        typed.displayText = "Idle time"
        XCTAssertTrue(GrownNote.paperChanged(from: pending, to: typed))
        var starred = heard
        starred.isStarredForSharing = true
        XCTAssertFalse(GrownNote.paperChanged(from: heard, to: starred), "a star leaves the paper as it is")
    }

    // MARK: Storage

    func testDestinationStoreRoundTripsAndOldFileNeverHoldsANewFolder() throws {
        let store = GrownNotesDestinationStore(fileURL: root.appendingPathComponent("support/GrownNotesDestinations.json"))
        XCTAssertEqual(try store.load(), [])
        try store.save([destination()])
        XCTAssertEqual(try store.load(), [destination()])
        // Switching an older folder over: saved here, then gone from the old file; if both hold it, this one wins.
        let oldStore = MarginOutputDestinationStore(fileURL: root.appendingPathComponent("support/MarginOutputDestinations.json"))
        let old = MarginOutputDestination(id: "old-1", name: "Notes folder", bookmark: Data([1]))
        try oldStore.save([old])
        let place = NotesPlace(notesSubfolder: nil, linksNotes: false, vaultName: nil, pathInVault: nil)
        let switched = try store.switchOver(old, oldStore: oldStore, place: place)
        XCTAssertFalse(switched.shapeChosen)
        XCTAssertEqual(try oldStore.load(), [])
        XCTAssertEqual(GrownNotesDestinationStore.merged(old: [old], grown: [switched]), [])
        // An unreadable value from a newer build loads paused.
        let json = #"{"version":1,"destinations":[{"id":"x","name":"n","bookmark":"","shape":"weekly"}]}"#
        try Data(json.utf8).write(to: store.fileURL)
        XCTAssertEqual(try store.load().first?.isEnabled, false)
    }

    // MARK: Link notes for Obsidian on a grown folder (#6356)

    func testFlippingLinksRewritesTheOpenUnchangedNoteAndNeverTheEditedOne() async throws {
        let m1 = margin("m1", "Idle time")
        try await deliver(item([m1]), destination(links: true))
        XCTAssertTrue(try read("The Quiet Engine.md").contains("From [[Harbor Review]]"))
        // Off: the same note, plain names, no block ids; no second file.
        try await deliver(item([m1]), destination(links: false))
        XCTAssertEqual(files(), ["The Quiet Engine.md"])
        var text = try read("The Quiet Engine.md")
        XCTAssertFalse(text.contains("[["))
        XCTAssertFalse(text.contains(" ^"))
        XCTAssertEqual(text.components(separatedBy: "Idle time").count - 1, 1, "the Margin is written once")
        // On again: back to links.
        try await deliver(item([m1]), destination(links: true))
        XCTAssertEqual(files(), ["The Quiet Engine.md"])
        text = try read("The Quiet Engine.md")
        XCTAssertTrue(text.contains("From [[Harbor Review]]"))
        XCTAssertTrue(text.contains("^" + VaultNoteNames.blockID(marginID: "m1")))
        // An edited note is never rewritten by a flip.
        let edited = text + "\nMy own line\n"
        try Data(edited.utf8).write(to: folder.appendingPathComponent("The Quiet Engine.md"))
        try await deliver(item([m1]), destination(links: false))
        XCTAssertEqual(try read("The Quiet Engine.md"), edited)
        XCTAssertEqual(files(), ["The Quiet Engine.md"], "no Margin is written a second time")
    }

    func testFlippingLinksOffInNotePerMarginKeepsTheSourceNoteAndWritesNoCopy() async throws {
        let m1 = margin("m1", "Idle time")
        try await deliver(item([m1]), destination(shape: .margin, links: true))
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md", "The Quiet Engine.md"])
        let source = try read("The Quiet Engine.md")
        try await deliver(item([m1]), destination(shape: .margin, links: false))
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md", "The Quiet Engine.md"], "nothing deleted, nothing copied")
        XCTAssertEqual(try read("The Quiet Engine.md"), source, "the source note, no longer planned, stays as last written")
        XCTAssertFalse(try read("The Quiet Engine – Idle time.md").contains("[["))
        try await deliver(item([m1]), destination(shape: .margin, links: true))
        XCTAssertEqual(files(), ["The Quiet Engine – Idle time.md", "The Quiet Engine.md"])
        XCTAssertTrue(try read("The Quiet Engine – Idle time.md").contains("[["))
    }

    func testTurningLinksOnFindsTheVaultButNeverMovesTheNotes() throws {
        let vault = root.appendingPathComponent("My Vault")
        try makeVault(vault)
        // The notes folder inside a vault: its name and path.
        let inside = vault.appendingPathComponent("Spoken Margins")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        XCTAssertEqual(GrownNotesDestination.vault(ofNotesFolder: inside)?.vaultName, "My Vault")
        XCTAssertEqual(GrownNotesDestination.vault(ofNotesFolder: inside)?.pathInVault, "Spoken Margins")
        // The notes folder is the vault itself.
        XCTAssertEqual(GrownNotesDestination.vault(ofNotesFolder: vault)?.vaultName, "My Vault")
        XCTAssertEqual(GrownNotesDestination.vault(ofNotesFolder: vault)?.pathInVault, "")
        // A plain folder holding two vaults would need "which vault?": nothing.
        let two = root.appendingPathComponent("Two")
        try makeVault(two.appendingPathComponent("A"))
        try makeVault(two.appendingPathComponent("B"))
        XCTAssertNil(GrownNotesDestination.vault(ofNotesFolder: two))
        // A plain folder in no vault (holding a "Spoken Margins" folder or not): nothing.
        let plain = root.appendingPathComponent("Plain")
        try FileManager.default.createDirectory(at: plain.appendingPathComponent("Spoken Margins"), withIntermediateDirectories: true)
        XCTAssertNil(GrownNotesDestination.vault(ofNotesFolder: plain)?.vaultName)
        XCTAssertNil(GrownNotesDestination.vault(ofNotesFolder: plain.appendingPathComponent("Spoken Margins"))?.vaultName)

        // The flip changes the switch and, turning on with no vault, takes only the vault's name and path.
        var plainFolder = destination(links: false)
        plainFolder.vaultName = nil
        plainFolder.pathInVault = nil
        plainFolder.notesSubfolder = "Spoken Margins"
        let on = plainFolder.linking(true, vault: (vaultName: "My Vault", pathInVault: "Spoken Margins"))
        XCTAssertTrue(on.linksNotes)
        XCTAssertEqual(on.vaultName, "My Vault")
        XCTAssertEqual(on.pathInVault, "Spoken Margins")
        XCTAssertEqual(on.notesSubfolder, "Spoken Margins", "where the notes go never moves")
        XCTAssertEqual(on.bookmark, plainFolder.bookmark)
        XCTAssertEqual(plainFolder.linking(true), plainFolder.linking(true, vault: nil))
        XCTAssertNil(plainFolder.linking(true).vaultName)
        // Off keeps the vault for a later on; on never replaces a known vault.
        let off = on.linking(false)
        XCTAssertFalse(off.linksNotes)
        XCTAssertEqual(off.vaultName, "My Vault")
        XCTAssertEqual(off.notesSubfolder, "Spoken Margins")
        XCTAssertEqual(off.linking(true, vault: (vaultName: "Work", pathInVault: nil)).vaultName, "My Vault")
    }
}
