import Foundation
import XCTest
@testable import SessionKit

/// #5551: an older folder's `Margin-<digest>.md` notes take readable names, on real temporary folders and the real
/// journal the old writer keeps.
final class OlderNotesRenamerTests: XCTestCase {
    private var root: URL!
    private var folder: URL!
    private var journal: AutomaticMarginWriter!
    private var grown: GrownNotesWriter!
    private let destination = "older-1"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("older-notes-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("Reading Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        journal = AutomaticMarginWriter(journalURL: root.appendingPathComponent("journal.json"))
        grown = GrownNotesWriter(journalURL: root.appendingPathComponent("grown.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func noteID(_ margin: String) -> String { "s1:" + margin }
    private func oldName(_ margin: String) -> String { "Margin-\(ListeningEdition.digest(noteID(margin))).md" }
    private func markdown(_ margin: String) -> String { "# The Quiet Engine\n\n> \(margin) words\n" }

    /// Writes Margin notes the way an older plain folder did.
    private func writeOld(_ margins: [String]) async throws {
        _ = try await journal.deliver(
            margins.map { AutomaticMarginWriter.Note(id: noteID($0), markdown: markdown($0)) }, to: folder, destinationID: destination
        )
    }

    private func lookup(_ words: [String: String?], title: String = "Field Notes on Tides") -> [String: OlderNotesRenamer.Margin] {
        Dictionary(uniqueKeysWithValues: words.map { id, text in
            (OlderNotesRenamer.noteDigest(sessionID: "s1", marginID: id),
             OlderNotesRenamer.Margin(title: title, margin: GrownMargin(id: id, sessionId: "s1", words: text, mediaTimeMs: 754_000)))
        })
    }

    private func renamer(_ margins: [String: OlderNotesRenamer.Margin]) -> OlderNotesRenamer {
        OlderNotesRenamer(journal: journal, grownWriter: grown, destinationID: destination, notesFolder: folder, access: folder, margins: margins)
    }

    private func files() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    private func text(_ name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    // MARK: Tests

    func testRenamesUneditedPlainNotesWithTheirBytesUnchanged() async throws {
        try await writeOld(["m1", "m2"])
        let margins = lookup(["m1": "The estuary keeps time better than I do.", "m2": "Tides are a clock."])
        let count = try await renamer(margins).count()
        XCTAssertEqual(count.renamable, 2)
        XCTAssertEqual(count.edited, 0)
        let result = try await renamer(margins).rename()
        XCTAssertEqual(result, OlderNotesRenameResult(renamed: 2, kept: 0, failed: []))
        XCTAssertEqual(try files(), [
            "Field Notes on Tides – The estuary keeps time better than I do.md", "Field Notes on Tides – Tides are a clock.md",
        ])
        XCTAssertEqual(try text("Field Notes on Tides – Tides are a clock.md"), markdown("m2"))
        // The journal names the new files: a second count finds nothing, and the entries carry the new names.
        let again = try await renamer(margins).count()
        XCTAssertEqual(again.renamable, 0)
        let entries = try await journal.entries(forDestination: destination)
        XCTAssertEqual(Set(entries.compactMap(\.fileName)), try files())
    }

    func testTheExampleIsTheFirstRenamableByOldName() async throws {
        try await writeOld(["m1", "m2"])
        let margins = lookup(["m1": "One.", "m2": "Two."])
        let count = try await renamer(margins).count()
        let first = [oldName("m1"), oldName("m2")].sorted()[0]
        XCTAssertEqual(count.example?.old, first)
        XCTAssertEqual(count.example?.new, first == oldName("m1") ? "Field Notes on Tides – One.md" : "Field Notes on Tides – Two.md")
    }

    func testAnEditedNoteIsNeverMovedAndCountsAsKept() async throws {
        try await writeOld(["m1", "m2"])
        try "my own words".write(to: folder.appendingPathComponent(oldName("m2")), atomically: true, encoding: .utf8)
        let margins = lookup(["m1": "One.", "m2": "Two."])
        let count = try await renamer(margins).count()
        XCTAssertEqual(count.renamable, 1)
        XCTAssertEqual(count.edited, 1)
        let result = try await renamer(margins).rename()
        XCTAssertEqual(result.renamed, 1)
        XCTAssertEqual(result.kept, 1)
        XCTAssertEqual(try text(oldName("m2")), "my own words")
    }

    func testANoteEditedBetweenCountAndRenameStays() async throws {
        try await writeOld(["m1"])
        let margins = lookup(["m1": "One."])
        let plan = try await renamer(margins).makePlan()
        try "changed".write(to: folder.appendingPathComponent(oldName("m1")), atomically: true, encoding: .utf8)
        let move = try XCTUnwrap(plan.moves.first)
        guard case .changed = OlderNotesRenamer.move(
            folder.appendingPathComponent(move.old), to: folder.appendingPathComponent(move.new), digest: move.digest
        ) else { return XCTFail("a changed note must not move") }
        XCTAssertEqual(try files(), [oldName("m1")])
    }

    func testANoteWithLegacyHeadingsCountsAsTheApps() async throws {
        // Builds before #6003 wrote "Spoken Margins AI Handoff: <title>"; the journal holds the digest of those bytes.
        let legacy = SessionExportMarkdownRenderer.withLegacyHeadings(markdown("m1"))
        XCTAssertNotEqual(legacy, markdown("m1"))
        _ = try await journal.deliver([.init(id: noteID("m1"), markdown: legacy)], to: folder, destinationID: destination)
        let count = try await renamer(lookup(["m1": "One."])).count()
        XCTAssertEqual(count.renamable, 1)
    }

    func testANoteNotDownloadedIsSkipped() async throws {
        try await writeOld(["m1", "m2"])
        // iCloud holds m2 as a placeholder: the file itself isn't here.
        try FileManager.default.removeItem(at: folder.appendingPathComponent(oldName("m2")))
        try Data().write(to: folder.appendingPathComponent(".\(oldName("m2")).icloud"))
        let count = try await renamer(lookup(["m1": "One.", "m2": "Two."])).count()
        XCTAssertEqual(count.renamable, 1)
        XCTAssertEqual(count.edited, 0)
    }

    func testAClashTakesTheNextNameAndNeverTakesAFileOver() async throws {
        try await writeOld(["m1", "m2", "m3"])
        try "listener's".write(to: folder.appendingPathComponent("Field Notes on Tides – Same.md"), atomically: true, encoding: .utf8)
        // A name the new notes' record holds is never taken either, even with no file on it yet.
        let margins = lookup(["m1": "Same.", "m2": "Same.", "m3": "Other."])
        let result = try await renamer(margins).rename()
        XCTAssertEqual(result.renamed, 3)
        XCTAssertEqual(try text("Field Notes on Tides – Same.md"), "listener's")
        XCTAssertTrue(try files().contains("Field Notes on Tides – Same 2.md"))
        XCTAssertTrue(try files().contains("Field Notes on Tides – Same 3.md"))
        XCTAssertTrue(try files().contains("Field Notes on Tides – Other.md"))
    }

    func testANameTheNewNotesRecordHoldsIsNotTaken() {
        let taken: Set<String> = [VaultNoteNames.fileKey("Field Notes on Tides – One.md")]
        XCTAssertEqual(OlderNotesRenamer.freeName(stem: "Field Notes on Tides – One", in: folder, taken: taken), "Field Notes on Tides – One 2.md")
        XCTAssertEqual(OlderNotesRenamer.freeName(stem: "field notes on tides – one", in: folder, taken: taken), "field notes on tides – one 2.md")
    }

    func testLongTitlesAndOtherScriptsMakeSafeNames() async throws {
        let cases: [(title: String, words: String)] = [
            (String(repeating: "Tides ", count: 50), String(repeating: "word ", count: 60)),
            ("東京の夜", "川は時間を覚えている"),
            ("صوت البحر", "المد يعرف الوقت"),
            ("Waves 🌊", "Salt and 🧂 time"),
            ("Cafe\u{301} Notes", "Re\u{301}sume\u{301} of the tide"),
        ]
        try await writeOld(cases.indices.map { "m\($0)" })
        var margins: [String: OlderNotesRenamer.Margin] = [:]
        for (index, entry) in cases.enumerated() {
            margins[OlderNotesRenamer.noteDigest(sessionID: "s1", marginID: "m\(index)")] = OlderNotesRenamer.Margin(
                title: entry.title, margin: GrownMargin(id: "m\(index)", sessionId: "s1", words: entry.words))
        }
        let result = try await renamer(margins).rename()
        XCTAssertEqual(result.renamed, cases.count)
        for name in try files() {
            XCTAssertLessThanOrEqual(name.utf8.count, 255, name)
            XCTAssertFalse(name.hasPrefix("Margin-"), name)
            XCTAssertEqual(name, name.precomposedStringWithCanonicalMapping, "NFD in, NFC out: \(name)")
        }
        XCTAssertTrue(try files().contains { $0.hasPrefix("東京の夜 – ") })
        XCTAssertTrue(try files().contains { $0.hasPrefix("صوت البحر – ") })
        XCTAssertTrue(try files().contains { $0.hasPrefix("Café Notes – ") })
    }

    func testItemNotesTheTestNoteAndLinkedNotesAreUntouched() async throws {
        try await writeOld(["m1"])
        _ = try await journal.deliver([
            .init(id: "item:i1", markdown: "# Item\n", fileName: "The Quiet Engine — Margins 3fa94c.md"),
            .init(id: "sample-margin", markdown: "# Spoken Margins test\n"),
            .init(id: noteID("m9"), markdown: "linked\n", fileName: "The Quiet Engine – Linked.md", nameStyle: AutomaticMarginWriter.linkedStyle),
        ], to: folder, destinationID: destination)
        let before = try files()
        // m9's Margin exists, but its note is linked: it already has a readable name.
        let result = try await renamer(lookup(["m1": "One.", "m9": "Linked."])).rename()
        XCTAssertEqual(result.renamed, 1)
        let after = try files()
        XCTAssertTrue(after.contains("The Quiet Engine — Margins 3fa94c.md"))
        XCTAssertTrue(after.contains("Margin-\(ListeningEdition.digest("sample-margin")).md"))
        XCTAssertTrue(after.contains("The Quiet Engine – Linked.md"))
        XCTAssertEqual(before.subtracting(after), [oldName("m1")])
    }

    func testADeletedMarginsNoteIsUntouched() async throws {
        try await writeOld(["m1", "gone"])
        let result = try await renamer(lookup(["m1": "One."])).rename()
        XCTAssertEqual(result.renamed, 1)
        XCTAssertEqual(result.kept, 0)
        XCTAssertTrue(try files().contains(oldName("gone")))
    }

    func testAnotherDestinationsNotesAreUntouched() async throws {
        _ = try await journal.deliver([.init(id: noteID("m1"), markdown: markdown("m1"))], to: folder, destinationID: "other")
        let count = try await renamer(lookup(["m1": "One."])).count()
        XCTAssertEqual(count.renamable, 0)
    }

    func testAStopBeforeTheJournalIsSavedLeavesNoCopyAndASmallerCount() async throws {
        try await writeOld(["m1", "m2", "m3"])
        let margins = lookup(["m1": "One.", "m2": "Two.", "m3": "Three."])
        // A rename stopped after moving one file and before its save: the file has its new name, the journal doesn't.
        let plan = try await renamer(margins).makePlan()
        let move = try XCTUnwrap(plan.moves.first)
        guard case .moved = OlderNotesRenamer.move(
            folder.appendingPathComponent(move.old), to: folder.appendingPathComponent(move.new), digest: move.digest
        ) else { return XCTFail("expected a move") }
        let count = try await renamer(margins).count()
        XCTAssertEqual(count.renamable, 2)
        _ = try await renamer(margins).rename()
        XCTAssertEqual(try files().count, 3, "no copy of the note moved before the stop")
        XCTAssertFalse(try files().contains { $0.hasPrefix("Margin-") })
    }

    func testSavesEveryFewMoves() async throws {
        try await writeOld(["m1", "m2", "m3"])
        let margins = lookup(["m1": "One.", "m2": "Two.", "m3": "Three."])
        let result = try await renamer(margins).rename(saveEvery: 2)
        XCTAssertEqual(result.renamed, 3)
        let entries = try await journal.entries(forDestination: destination)
        XCTAssertEqual(entries.compactMap(\.fileName).count, 3)
    }

    func testShortOldNames() {
        let digest = ListeningEdition.digest("s1:m1")
        let short = OlderNoteName.short(marginNoteDigest: digest)
        XCTAssertEqual(short, "Margin-\(digest.prefix(8))…\(digest.suffix(4)).md")
        XCTAssertEqual(OlderNoteName.short(fileName: "Margin-\(digest).md"), short)
        XCTAssertEqual(OlderNoteName.short(fileName: "The Quiet Engine — Margins 3fa94c.md"), "The Quiet Engine — Margins 3fa94c.md")
    }

    // MARK: Switching an older per-source folder

    func testEarlierMarginsAreTheMarginsOfSourcesWithNoOldNote() {
        let done = GrownItem(id: "done", title: "Done", source: nil, publisher: nil, margins: [GrownMargin(id: "a", sessionId: "s", words: "x")])
        let unfinished = GrownItem(id: "open", title: "Open", source: nil, publisher: nil, margins: [GrownMargin(id: "b", sessionId: "s", words: "y")])
        let empty = GrownItem(id: "empty", title: "Empty", source: nil, publisher: nil, margins: [])
        let digests: Set<String> = [ListeningEdition.digest(ItemMarginNote.noteID(itemId: "done"))]
        XCTAssertEqual(OlderFolderSwitch.earlierMargins(
            items: [done, unfinished, empty], completedAt: [:], itemNotesSince: nil, journalDigests: digests
        ), ["s::b"])
    }

    /// The audit on 6f7d6a2, scenario A: a folder wrote per-Margin notes, then went per-source. A Margin with a
    /// `Margin-<digest>.md` note is not owed again (the rename gives it its readable name); one recorded after is.
    func testEarlierMarginsLeaveOutMarginsWithAPerMarginNote() {
        let item = GrownItem(id: "x", title: "X", source: nil, publisher: nil, margins: [
            GrownMargin(id: "written", sessionId: "s", words: "Had its own note."),
            GrownMargin(id: "later", sessionId: "s", words: "After per-source."),
        ])
        let digests: Set<String> = [OlderNotesRenamer.noteDigest(sessionID: "s", marginID: "written")]
        XCTAssertEqual(OlderFolderSwitch.earlierMargins(
            items: [item], completedAt: [:], itemNotesSince: Date(timeIntervalSince1970: 1_000), journalDigests: digests
        ), ["s::later"])
    }

    /// Scenario B: sources finished before per-source was turned on were never meant to get a note, so the switch
    /// doesn't write one for each. A source finished since, or not finished, is owed.
    func testEarlierMarginsLeaveOutSourcesFinishedBeforePerSource() {
        let since = Date(timeIntervalSince1970: 1_000)
        let items = ["before", "after", "open"].map {
            GrownItem(id: $0, title: $0, source: nil, publisher: nil, margins: [GrownMargin(id: "m-\($0)", sessionId: "s-\($0)", words: "w")])
        }
        let completedAt = ["before": since.addingTimeInterval(-1), "after": since]
        XCTAssertEqual(OlderFolderSwitch.earlierMargins(
            items: items, completedAt: completedAt, itemNotesSince: since, journalDigests: []
        ), ["s-after::m-after", "s-open::m-open"])
        // A folder set per-source from the start (no date) wrote every finished source: each without a note is owed.
        XCTAssertEqual(OlderFolderSwitch.earlierMargins(
            items: items, completedAt: completedAt, itemNotesSince: nil, journalDigests: []
        ), ["s-before::m-before", "s-after::m-after", "s-open::m-open"])
    }

    func testSwitchOverRecordsEarlierMarginsAndAnOlderBuildIgnoresThem() throws {
        let store = GrownNotesDestinationStore(fileURL: root.appendingPathComponent("grown-destinations.json"))
        let oldStore = MarginOutputDestinationStore(fileURL: root.appendingPathComponent("destinations.json"))
        let old = MarginOutputDestination(id: destination, name: "Reading Vault", bookmark: Data([1]))
        try oldStore.save([old])
        let switched = try store.switchOver(old, oldStore: oldStore, place: NotesPlace(notesSubfolder: nil, linksNotes: false, vaultName: nil, pathInVault: nil), earlierMargins: ["b"])
        XCTAssertEqual(switched.earlierMargins, ["b"])
        XCTAssertEqual(try store.load().first?.earlierMargins, ["b"])
        // A destination saved without the key (an earlier build since #6041) reads as none.
        var plain = switched
        plain.earlierMargins = nil
        let data = try JSONEncoder().encode(plain)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("earlierMargins"))
        XCTAssertNil(try JSONDecoder().decode(GrownNotesDestination.self, from: data).earlierMargins)
    }

    // MARK: Spoken Notes into a grown folder

    func testASpokenNoteNeverRemakesAMissingNotesFolder() {
        XCTAssertEqual(GrownSpokenNoteTarget.action(notesFolderExists: true, hasWritten: true), .write)
        XCTAssertEqual(GrownSpokenNoteTarget.action(notesFolderExists: false, hasWritten: false), .create)
        XCTAssertEqual(GrownSpokenNoteTarget.action(notesFolderExists: false, hasWritten: true), .skip)
    }
}
