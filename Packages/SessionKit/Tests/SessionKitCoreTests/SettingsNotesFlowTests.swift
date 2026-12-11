import XCTest
@testable import SessionKit

final class SettingsNotesFlowTests: XCTestCase {
    private let clippings = SettingsNotesFlow.Folder(name: "Clippings", location: "Obsidian › Vault")
    private let margins = SettingsNotesFlow.Folder(name: "Margins", location: "Obsidian › Vault")

    /// The owner's phone: an import folder and a notes folder, and nothing said which was which (#5609).
    func testBothSidesAreNamed() {
        let flow = SettingsNotesFlow(incoming: [clippings], outgoing: [margins])
        XCTAssertEqual(flow.inTitle, "Clippings")
        XCTAssertEqual(flow.outTitle, "Margins")
        XCTAssertEqual(flow.inDetail, "Obsidian › Vault")
        XCTAssertEqual(flow.accessibilityLabel, "Files come in from Clippings. Margins go out to Margins.")
        XCTAssertNil(flow.problemLine)
    }

    func testEmptySidesSayNoFolder() {
        let flow = SettingsNotesFlow(incoming: [], outgoing: [])
        XCTAssertEqual(flow.inTitle, SettingsNotesFlow.noInFolder)
        XCTAssertEqual(flow.outTitle, SettingsNotesFlow.noOutFolder)
        XCTAssertNil(flow.inDetail)
        XCTAssertEqual(flow.accessibilityLabel, "No folder brings files in. Margins aren't saved to a folder yet.")
    }

    func testMoreThanOneFolderShowsACount() {
        let flow = SettingsNotesFlow(incoming: [clippings, .init(name: "Papers"), .init(name: "Books")], outgoing: [margins, .init(name: "Work")])
        XCTAssertEqual(flow.inTitle, "Clippings +2")
        XCTAssertEqual(flow.outTitle, "Margins +1")
        XCTAssertTrue(flow.accessibilityLabel.contains("Clippings, Papers and Books"))
        XCTAssertTrue(flow.accessibilityLabel.contains("Margins and Work"))
    }

    func testBlankNamesAndLocationsAreCleaned() {
        let folder = SettingsNotesFlow.Folder(name: "  ", location: "  ")
        XCTAssertEqual(folder.name, "Folder")
        XCTAssertNil(folder.location)
    }

    /// The Test Desk's capture showed "Clippings" under "Clippings": a location that repeats the name is dropped.
    func testALocationThatRepeatsTheNameIsDropped() {
        XCTAssertNil(SettingsNotesFlow.Folder(name: "Clippings", location: "Clippings").location)
        XCTAssertNil(SettingsNotesFlow.Folder(name: "Clippings", location: " clippings ").location)
        XCTAssertNil(SettingsNotesFlow.Folder(name: "Café", location: "cafe").location)
        XCTAssertEqual(SettingsNotesFlow.Folder(name: "Clippings", location: "Obsidian › Clippings").location, "Obsidian › Clippings")
    }

    /// "7 failed" said nothing about why; the row now says how many and the reason most of them give.
    func testFailuresSayHowManyAndWhy() {
        let reasons = Array(repeating: "The page has no readable text.", count: 5) + ["Error Domain=NSURLErrorDomain Code=-1009", "Other thing happened here."]
        let flow = SettingsNotesFlow(incoming: [clippings], outgoing: [margins], failedImports: 7, failureReasons: reasons)
        XCTAssertEqual(flow.problemLine, "7 shares couldn't be added")
        XCTAssertEqual(flow.problemReason, "The page has no readable text.")
        XCTAssertTrue(flow.accessibilityLabel.hasSuffix("7 shares couldn't be added: The page has no readable text."))
        XCTAssertEqual(SettingsNotesFlow(incoming: [], outgoing: [], failedImports: 1).problemLine, "1 share couldn't be added")
    }

    /// #4342: Zotero and Readwise go out too, after the folders, each only while it is sending.
    func testZoteroAndReadwiseJoinTheOutSide() {
        let folderOnly = SettingsNotesFlow(incoming: [], outgoing: [margins])
        XCTAssertEqual(folderOnly.outTitle, "Margins")
        XCTAssertEqual(folderOnly.outSymbol, "folder")
        XCTAssertNil(folderOnly.problemLine)

        let zoteroOnly = SettingsNotesFlow(incoming: [], outgoing: [.zotero])
        XCTAssertEqual(zoteroOnly.outTitle, "Zotero")
        XCTAssertEqual(zoteroOnly.outSymbol, "text.book.closed")
        XCTAssertEqual(zoteroOnly.accessibilityLabel, "No folder brings files in. Margins go out to Zotero.")

        let readwiseOnly = SettingsNotesFlow(incoming: [], outgoing: [.readwise])
        XCTAssertEqual(readwiseOnly.outTitle, "Readwise")
        XCTAssertEqual(readwiseOnly.outSymbol, "book.closed")

        let all = SettingsNotesFlow(incoming: [clippings], outgoing: [margins, .zotero, .readwise])
        XCTAssertEqual(all.outTitle, "Margins +2")
        XCTAssertEqual(all.outSymbol, "folder")
        XCTAssertTrue(all.accessibilityLabel.contains("Margins go out to Margins, Zotero and Readwise."))

        let zoteroAndReadwise = SettingsNotesFlow(incoming: [], outgoing: [.zotero, .readwise])
        XCTAssertEqual(zoteroAndReadwise.outTitle, "Zotero +1")
        XCTAssertEqual(SettingsNotesFlow(incoming: [], outgoing: [margins, .zotero]).accessibilityLabel,
                       "No folder brings files in. Margins go out to Margins and Zotero.")
    }

    /// "Zotero paused" shows when nothing failed to import; a failed import stays first.
    func testZoteroPausedComesAfterImportFailures() {
        let paused = SettingsNotesFlow(incoming: [], outgoing: [.zotero], zoteroPaused: true)
        XCTAssertEqual(paused.problemLine, "Zotero paused")
        XCTAssertNil(paused.problemReason)
        XCTAssertTrue(paused.accessibilityLabel.hasSuffix("Zotero paused."))
        let both = SettingsNotesFlow(incoming: [], outgoing: [.zotero], failedImports: 2,
                                     failureReasons: ["The page has no readable text.", "The page has no readable text."], zoteroPaused: true)
        XCTAssertEqual(both.problemLine, "2 shares couldn't be added")
        XCTAssertEqual(both.problemReason, "The page has no readable text.")
    }

    /// With no majority the card still says why: the most common reason, or that each differs.
    func testHeadlineWithoutAMajority() {
        XCTAssertEqual(ImportInboxReason.headline(["One reason here.", "One reason here.", "Two reason here.", "Three reason here.", "Four reason here."]), "Most often: One reason here.")
        XCTAssertEqual(ImportInboxReason.headline(["One reason here.", "Two reason here.", "Three reason here."]), "Each failed for a different reason. Open the list to see them.")
        XCTAssertNil(ImportInboxReason.headline([]))
        XCTAssertEqual(ImportInboxReason.headline(["Same reason here.", "Same reason here.", "Other reason here."]), "Same reason here.")
    }

    func testSplitReasonsGiveNoMainReason() {
        XCTAssertNil(ImportInboxReason.mainReason(["One reason here.", "Two reason here.", "Three reason here."]))
        XCTAssertNil(ImportInboxReason.mainReason([]))
        XCTAssertEqual(ImportInboxReason.mainReason(["One reason here.", "Two reason here."]), "One reason here.")
        // Raw codes read as the fallback, so they group together.
        XCTAssertEqual(ImportInboxReason.mainReason(["unsupported_url", "Error Domain=X", "A sentence here."]), ImportInboxReason.fallback)
    }

    /// Diagnostics gets kinds and counts, never the link or the error text (#5609).
    func testDiagnosticSummaryCarriesOnlyKindsAndCounts() {
        let summary = ImportInboxReason.diagnosticSummary([
            (kind: "link", reason: "The Internet connection appears to be offline."),
            (kind: "article", reason: "The page has no readable text."),
            (kind: "article", reason: "Error Domain=Secret Code=1 \"https://example.com/private\""),
            (kind: "link", reason: "The server returned 404 for https://example.com/x."),
        ])
        XCTAssertEqual(summary, "4 · article:2 link:2 · network:1 no_content:1 not_found:1 unreadable:1")
        XCTAssertFalse(summary.contains("example.com"))
        XCTAssertEqual(ImportInboxReason.diagnosticSummary([]), "0")
    }

    func testDiagnosticKindTable() {
        let rows: [(String, String)] = [
            ("The request timed out.", "network"),
            ("A server with the specified hostname could not be found.", "network"),
            ("That page was not found.", "not_found"),
            ("You need to sign in to read this.", "access"),
            ("This link isn't a podcast feed.", "unsupported"),
            ("The article is empty.", "no_content"),
            ("", "unreadable"),
            ("CODE_ONLY", "unreadable"),
            ("Something odd went wrong today.", "other"),
        ]
        for (raw, kind) in rows { XCTAssertEqual(ImportInboxReason.diagnosticKind(raw), kind, raw) }
    }

    // MARK: kept in the app (#5554)

    func testKeptInAppWithNoFolderSaysMarginsStayInTheApp() {
        let flow = SettingsNotesFlow(incoming: [], outgoing: [], keptInApp: true)
        XCTAssertEqual(flow.outSideLabel, "Margins stay")
        XCTAssertEqual(flow.outTitle, "In the app")
        XCTAssertEqual(flow.accessibilityLabel, "No folder brings files in. Margins stay in the app.")
    }

    func testAFolderWinsOverKeptInApp() {
        let flow = SettingsNotesFlow(incoming: [], outgoing: [margins], keptInApp: true)
        XCTAssertEqual(flow.outSideLabel, SettingsNotesFlow.outLabel)
        XCTAssertEqual(flow.outTitle, "Margins")
    }

    func testNotKeptStillSaysNoFolderYet() {
        let flow = SettingsNotesFlow(incoming: [], outgoing: [])
        XCTAssertEqual(flow.outSideLabel, "Margins go out to")
        XCTAssertEqual(flow.outTitle, SettingsNotesFlow.noOutFolder)
    }
}
