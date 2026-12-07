import Foundation
import SessionKit
import SessionKitTestInputs
import XCTest

/// Help gives one answer for getting a Safari page in: Share, then Spoken Margins (#5527). The Shortcut action stays
/// in the Shortcuts app for automations, but nothing a listener reads points at it any more.
final class SafariArticleHelpTests: XCTestCase {
    /// The sibling check: the Shortcut's name may appear only in its own intent, so a second Help answer (in Help, the
    /// welcome item or any other screen's words) can't come back. Comments don't count.
    func testOnlyTheShortcutIntentNamesTheAddArticleShortcut() throws {
        let roots = [try TestInputs.directory(.appSources), TestInputs.packageURL("Sources/SessionKit")]
        var offenders: [String] = []
        for root in roots {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }
                .filter { $0.pathExtension == "swift" } ?? []
            XCTAssertFalse(files.isEmpty, "no Swift files under \(root.path)")
            for file in files where file.lastPathComponent != "AddArticleShortcutIntent.swift" {
                let code = TestInputs.withoutComments(try String(contentsOf: file, encoding: .utf8))
                if code.contains("Add Article to Spoken Margins") { offenders.append(file.lastPathComponent) }
            }
        }
        XCTAssertEqual(offenders.sorted(), [], "only AddArticleShortcutIntent.swift may name the Shortcut")
    }

    func testTheSafariExtensionSentenceIsKeptWordForWord() {
        XCTAssertEqual(
            SafariArticleHelp.extensionSentence,
            "In Safari, open Manage Extensions and enable Spoken Margins Text. Tap the extension once to send the readable page to Spoken Margins."
        )
        XCTAssertEqual(SafariArticleHelp.steps, ["Share", "Spoken Margins", "In your Library"])
    }

    func testNeitherHelpNorTheWelcomeItemMentionsAShortcut() {
        let words = [
            SafariArticleHelp.title, SafariArticleHelp.phoneShareHint, SafariArticleHelp.pictureAccessibilityLabel,
            SafariArticleHelp.extensionHeading, SafariArticleHelp.extensionSentence,
        ] + SafariArticleHelp.steps + [WelcomeSample.markdown()]
        for text in words {
            XCTAssertFalse(text.contains("Shortcut"), text)
        }
    }

    /// The section sits right after the checklist row it answers and right before the share-sheet guide it leans on.
    func testHelpShowsSafariArticlesBetweenBringInYourContentAndTheShareSheetGuide() throws {
        let help = try TestInputs.code(.appSources, "HelpScreen.swift")
        let bringIn = try XCTUnwrap(help.range(of: "Section(\"Bring In Your Content\")"))
        let safari = try XCTUnwrap(help.range(of: "Section(SafariArticleHelp.title)"))
        let guide = try XCTUnwrap(help.range(of: "Section(ShareSheetHelp.title)"))
        XCTAssertLessThan(bringIn.lowerBound, safari.lowerBound)
        XCTAssertLessThan(safari.lowerBound, guide.lowerBound)
        XCTAssertNil(help.range(of: "Section(\"Safari Articles\")"), "one Safari Articles section, from SafariArticleHelp")
    }
}
