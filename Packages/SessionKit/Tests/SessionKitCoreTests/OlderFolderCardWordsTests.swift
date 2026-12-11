import XCTest
@testable import SessionKit

/// #5551: the words of the older-folder cards.
final class OlderFolderCardWordsTests: XCTestCase {
    private func folder(linked: Bool = false, starred: Bool = false, people: Bool = false) -> OlderFolderCardWords.OldFolder {
        .init(linksNotes: linked, starredOnly: starred, createsPersonNotes: people)
    }

    func testSwitchCardTitleAndNowName() {
        XCTAssertEqual(OlderFolderCardWords.switchTitle(folder()), "Give new notes readable names")
        XCTAssertTrue(OlderFolderCardWords.showsNowName(folder()))
        XCTAssertEqual(OlderFolderCardWords.switchTitle(folder(linked: true)), "How should Margins arrive?")
        XCTAssertFalse(OlderFolderCardWords.showsNowName(folder(linked: true)))
    }

    func testTheLineUnderTheCardSaysOnlyWhatTheSwitchDrops() {
        XCTAssertNil(OlderFolderCardWords.dropsLine(folder()))
        XCTAssertEqual(OlderFolderCardWords.dropsLine(folder(starred: true)), "New notes hold every Margin, not only starred ones.")
        XCTAssertEqual(OlderFolderCardWords.dropsLine(folder(people: true)), "New notes make no notes for people or publishers.")
        XCTAssertEqual(OlderFolderCardWords.dropsLine(folder(linked: true)), "New notes make no notes for people or publishers.")
        XCTAssertEqual(OlderFolderCardWords.dropsLine(folder(linked: true, starred: true)),
                       "New notes hold every Margin, not only starred ones, and make no notes for people or publishers.")
    }

    func testOlderNotesCardCounts() {
        XCTAssertEqual(OlderFolderCardWords.olderNotesTitle(197), "197 older notes still have code names")
        XCTAssertEqual(OlderFolderCardWords.olderNotesTitle(1), "1 older note still has a code name")
        XCTAssertEqual(OlderFolderCardWords.renameButton(197), "Rename 197 Notes")
        XCTAssertEqual(OlderFolderCardWords.renameButton(1), "Rename 1 Note")
        XCTAssertEqual(OlderFolderCardWords.confirmTitle(197), "Rename 197 notes?")
        XCTAssertEqual(OlderFolderCardWords.renamedTitle(197), "197 notes renamed")
        XCTAssertNil(OlderFolderCardWords.keptLine(0))
        XCTAssertEqual(OlderFolderCardWords.keptLine(3), "3 you changed kept their names.")
    }

    func testConfirmationUsesOneRealExample() {
        let digest = String(repeating: "77b1e0d4", count: 8)
        let example = OlderNotesCount.Example(old: "Margin-\(digest).md", new: "Field Notes on Tides – The estuary keeps time better than I do.md")
        XCTAssertEqual(OlderFolderCardWords.confirmMessage(example: example),
                       "Margin-77b1e0d4…e0d4.md becomes “Field Notes on Tides – The estuary keeps time better than I do.md”. "
                       + "Notes you changed keep their names. A link you made to an old name will stop working.")
        XCTAssertEqual(OlderFolderCardWords.renameHint(example: example.new),
                       "Gives them names like Field Notes on Tides – The estuary keeps time better than I do.")
    }

    func testMissingFolderNamesTheRealFolder() {
        XCTAssertEqual(OlderFolderCardWords.missingTitle("Listening notes"), "Can't find Listening notes")
        XCTAssertEqual(OlderFolderCardWords.notesFolderName(notesSubfolder: "Spoken Margins", pickedName: "My Vault"), "Spoken Margins")
        XCTAssertEqual(OlderFolderCardWords.notesFolderName(notesSubfolder: nil, pickedName: "My Vault"), "My Vault")
    }
}
