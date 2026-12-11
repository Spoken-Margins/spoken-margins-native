import Foundation
import XCTest
@testable import SessionKit

/// #5551: a "Spoken Margins" folder renamed or moved in Files is chosen again where it is now, and notes keep growing
/// there with no copy.
final class GrownNotesChooseAgainTests: XCTestCase {
    private var root: URL!
    private var vault: URL!
    private var writer: GrownNotesWriter!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("choose-again-\(UUID().uuidString)", isDirectory: true)
        vault = root.appendingPathComponent("My Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        writer = GrownNotesWriter(journalURL: root.appendingPathComponent("grown.json"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func item(_ margins: [String]) -> GrownItem {
        GrownItem(id: "i1", title: "The Quiet Engine", source: nil, publisher: nil,
                  margins: margins.map { GrownMargin(id: $0, sessionId: "s1", words: "Words of \($0).") })
    }

    private func files(_ folder: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") })
    }

    func testARenamedFolderChosenAgainCarriesOnWithNoCopy() async throws {
        let destination = GrownNotesDestination(
            id: "d1", name: "My Vault", bookmark: Data([1]), notesSubfolder: "Spoken Margins", linksNotes: true,
            vaultName: "My Vault", pathInVault: "Spoken Margins", shape: .margin
        )
        let notes = destination.notesFolder(in: vault)
        _ = try await writer.deliver(items: [item(["m1"])], destination: destination, access: vault, notesFolder: notes)
        let written = try files(notes)
        XCTAssertFalse(written.isEmpty)

        // Renamed in Files: the next pass finds the folder missing and writes nothing.
        let renamed = vault.appendingPathComponent("Listening notes", isDirectory: true)
        try FileManager.default.moveItem(at: notes, to: renamed)
        let missing = try await writer.deliver(items: [item(["m1", "m2"])], destination: destination, access: vault, notesFolder: notes)
        XCTAssertTrue(missing.folderMissing)

        // Choose It Again picks the renamed folder itself: it holds this folder's files.
        let holds = try await writer.holdsFiles(of: "d1", in: renamed, access: renamed)
        XCTAssertTrue(holds)
        let moved = destination.chosenAgain(picked: renamed)
        XCTAssertNil(moved.notesSubfolder)
        XCTAssertEqual(moved.vaultName, "My Vault")
        XCTAssertEqual(moved.pathInVault, "Listening notes", "Open in Obsidian follows the folder")
        XCTAssertTrue(moved.linksNotes)
        XCTAssertEqual(moved.notesFolder(in: renamed).standardizedFileURL, renamed.standardizedFileURL)

        _ = try await writer.deliver(items: [item(["m1", "m2"])], destination: moved, access: renamed, notesFolder: moved.notesFolder(in: renamed))
        let after = try files(renamed)
        XCTAssertTrue(after.isSuperset(of: written), "the notes already there are kept")
        XCTAssertEqual(after.count, written.count + 1, "only the new Margin's note is added: no copy")
        XCTAssertFalse(FileManager.default.fileExists(atPath: notes.path), "nothing is made beside the renamed folder")
    }

    func testAPlainFolderChosenAgainKeepsNoVault() {
        let destination = GrownNotesDestination(
            id: "d1", name: "Notes", bookmark: Data([1]), notesSubfolder: "Spoken Margins", linksNotes: false
        )
        let moved = destination.chosenAgain(picked: root.appendingPathComponent("Elsewhere"))
        XCTAssertNil(moved.notesSubfolder)
        XCTAssertNil(moved.vaultName)
        XCTAssertNil(moved.pathInVault)
        XCTAssertFalse(moved.linksNotes)
    }

    func testAFolderHoldingNoneOfItsFilesFallsToChangeFolder() async throws {
        let destination = GrownNotesDestination(
            id: "d1", name: "My Vault", bookmark: Data([1]), notesSubfolder: "Spoken Margins", linksNotes: true
        )
        _ = try await writer.deliver(items: [item(["m1"])], destination: destination, access: vault, notesFolder: destination.notesFolder(in: vault))
        let other = root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let holds = try await writer.holdsFiles(of: "d1", in: other, access: other)
        XCTAssertFalse(holds)
    }

    /// The audit on 6f7d6a2: Reselect Folder on the vault, whose root holds the listener's own note named like one of the
    /// app's, carries on in "Spoken Margins" and never moves the notes to the vault root.
    func testReselectingTheVaultKeepsTheNotesInTheirFolder() async throws {
        let destination = GrownNotesDestination(
            id: "d1", name: "My Vault", bookmark: Data([1]), notesSubfolder: "Spoken Margins", linksNotes: true,
            vaultName: "My Vault", pathInVault: "Spoken Margins", shape: .item
        )
        let notes = destination.notesFolder(in: vault)
        _ = try await writer.deliver(items: [item(["m1"])], destination: destination, access: vault, notesFolder: notes)
        let name = try XCTUnwrap(try files(notes).first)
        try Data("My own book note.".utf8).write(to: vault.appendingPathComponent(name))
        let writer = self.writer!
        let vault = self.vault!
        let holds: @Sendable (URL) async throws -> Bool = { try await writer.holdsFiles(of: "d1", in: $0, access: vault) }

        let reselected = try await destination.pick(vault, notesFolderMissing: false, holdsFiles: holds)
        XCTAssertEqual(reselected, .carriesOn)
        let whileMissing = try await destination.pick(vault, notesFolderMissing: true, holdsFiles: holds)
        XCTAssertEqual(whileMissing, .carriesOn, "the notes folder is there after all: it wins over the root's file")

        // The notes folder renamed in Files: Choose It Again on it, only while the page says it is missing.
        let renamed = vault.appendingPathComponent("Listening notes", isDirectory: true)
        try FileManager.default.moveItem(at: notes, to: renamed)
        let chosen = try await destination.pick(renamed, notesFolderMissing: true, holdsFiles: holds)
        XCTAssertEqual(chosen, .chosenAgain)
        let changed = try await destination.pick(renamed, notesFolderMissing: false, holdsFiles: holds)
        XCTAssertEqual(changed, .startsAfresh)
        let rootPick = try await destination.pick(vault, notesFolderMissing: false, holdsFiles: holds)
        XCTAssertEqual(rootPick, .startsAfresh, "a root file of the listener's never makes the vault the notes folder")
    }

    func testTheMissingLineNamesTheRealFolder() {
        XCTAssertEqual(GrownNotesWriter.folderMissingLine(folderName: "My Vault"),
                       "Needs attention: the Spoken Margins folder isn't in My Vault.")
        XCTAssertEqual(GrownNotesWriter.folderMissingLine(folderName: "My Vault", notesFolderName: "Listening notes"),
                       "Needs attention: the Listening notes folder isn't in My Vault.")
        let destination = GrownNotesDestination(id: "d", name: "V", bookmark: Data(), notesSubfolder: "A/Listening notes", linksNotes: false)
        XCTAssertEqual(destination.notesFolderName(pickedName: "V"), "Listening notes")
        var direct = destination
        direct.notesSubfolder = nil
        XCTAssertEqual(direct.notesFolderName(pickedName: "Elsewhere"), "Elsewhere")
    }
}
