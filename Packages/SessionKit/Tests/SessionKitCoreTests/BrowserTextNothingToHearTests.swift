import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #6750: a shared page with no text is refused with a sentence the Import Inbox shows as it is, not a code that it
/// could only show as "It couldn't be read.".
final class BrowserTextNothingToHearTests: XCTestCase {
    func testAPageWithNoTextSaysThereWasNothingToListenTo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let engine = SessionEngine(profile: RuntimeCapabilityProfile(id: "test", displayName: "Test",
            capabilities: ["sync": ["canonical_persistence", "browser_session_handoff"]]), repository: store)

        let rows: [(BrowserTextCaptureMode, String, String, BrowserTextContentFormat, String)] = [
            (.readablePage, "about:blank", "", .plainText, BrowserTextNothingToHear.pageReason),
            (.readablePage, "about:blank", "  \n\t ", .markdown, BrowserTextNothingToHear.pageReason),
            (.readablePage, "https://example.com/loading", "\n\n", .plainText, BrowserTextNothingToHear.pageReason),
            (.selectedText, "https://example.com/a", " ", .plainText, BrowserTextNothingToHear.selectionReason),
            (.markdownFile, "file:///private/var/mobile/tmp/empty.md", "   ", .markdown, BrowserTextNothingToHear.fileReason),
            (.plainTextFile, "shared-file://share-sheet/empty.txt", "\n", .plainText, BrowserTextNothingToHear.fileReason),
        ]
        for (mode, url, text, format, reason) in rows {
            let handoff = BrowserTextHandoff(captureMode: mode, source: BrowserTextSource(url: url, title: "Untitled"),
                                             text: text, contentFormat: format)
            XCTAssertThrowsError(try engine.importBrowserTextInBackgroundWithOutcome(handoff), url) { error in
                XCTAssertEqual(error as? BrowserTextNothingToHear, BrowserTextNothingToHear(captureMode: mode), url)
                XCTAssertEqual(ImportInboxReason.plain(error.localizedDescription), reason, url)
            }
        }
        XCTAssertEqual(try store.listItems().count, 0)
        for reason in [BrowserTextNothingToHear.pageReason, BrowserTextNothingToHear.selectionReason, BrowserTextNothingToHear.fileReason] {
            XCTAssertEqual(ImportInboxReason.diagnosticKind(reason), "no_content", reason)
        }
    }
}
