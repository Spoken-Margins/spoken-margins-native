import Foundation
import XCTest
@testable import SessionKit

/// #5838: the screenshot shortcut's rule, and the one look at its pictures on the next app open.
final class ScreenshotPictureChecksTests: XCTestCase {
    private let start = ISO8601DateFormatter().date(from: "2026-12-18T10:00:00Z")!
    private let photo = LiveSessionPhoto(path: "SpokenMargins/live-photos/s/a.jpg", widthPx: 1_179, heightPx: 2_048, byteCount: 400_000)!

    private func session(id: String = "s", title: String = "The History of Rivers") -> LiveSession {
        var live = LiveSession(id: id, kind: .other, title: title, startedAt: start, endedAt: nil)
        var spoken = live.margin(id: "a", text: "The delta map is the key slide.", markedAt: start.addingTimeInterval(600))
        spoken.photo = photo
        spoken.audioPath = "SpokenMargins/live-audio/s/a.m4a"
        var bare = live.margin(id: "b", text: "", markedAt: start.addingTimeInterval(900))
        bare.photo = photo
        let plain = live.margin(id: "c", text: "no picture", markedAt: start.addingTimeInterval(1_000))
        live.margins = [spoken, bare, plain]
        return live
    }

    // MARK: The shortcut's rule

    func testTheShortcutRecordsOnlyWithALiveSessionAndNoCall() {
        XCTAssertEqual(ScreenshotShortcutRecipe.outcome(isLiveSessionRunning: true, isCallOn: false), .record)
        XCTAssertEqual(ScreenshotShortcutRecipe.outcome(isLiveSessionRunning: true, isCallOn: true), .stop, "on a call nothing is recorded or handed over")
        XCTAssertEqual(ScreenshotShortcutRecipe.outcome(isLiveSessionRunning: false, isCallOn: false), .stop)
        XCTAssertEqual(ScreenshotShortcutRecipe.outcome(isLiveSessionRunning: false, isCallOn: true), .stop)
    }

    func testTheRecipeChecksBeforeItTakesOrRecordsAnything() {
        let steps = ScreenshotShortcutRecipe.steps.map(\.glyph)
        let lastCheck = try! XCTUnwrap(steps.lastIndex(of: .check))
        XCTAssertLessThan(lastCheck, try! XCTUnwrap(steps.firstIndex(of: .screenshot)), "the picture is never taken before the checks")
        XCTAssertLessThan(lastCheck, try! XCTUnwrap(steps.firstIndex(of: .record)))
        XCTAssertTrue(ScreenshotShortcutRecipe.steps.contains { $0.text.contains("Is a Call On?") })
        XCTAssertTrue(ScreenshotShortcutRecipe.steps.contains { $0.text.contains("Is a Live Session Running?") })
        XCTAssertTrue(ScreenshotShortcutRecipe.steps.last!.text.contains("Check the Picture Later"))
    }

    // MARK: The checks

    func testOnlyMarginsThatStillHaveTheirPictureAreAskedAbout() {
        var checks = ScreenshotPictureChecks()
        for id in ["a", "b", "c", "gone"] { checks.add(.init(sessionId: "s", marginId: id, addedAt: start)) }
        checks.add(.init(sessionId: "lined-up", marginId: "a", addedAt: start))
        let rows = checks.rows(in: [session()])
        XCTAssertEqual(rows.map(\.margin.id), ["a", "b"], "no picture, a deleted Margin and a session no longer live drop out")
        XCTAssertEqual(rows.first?.sessionTitle, "The History of Rivers")
    }

    func testASessionLinedUpIntoTheLibraryIsNotAskedAbout() {
        var saved = session()
        saved.savedItemId = "item-1"
        let checks = ScreenshotPictureChecks(checks: [.init(sessionId: "s", marginId: "a", addedAt: start)])
        XCTAssertTrue(checks.rows(in: [saved]).isEmpty, "its item shows the same picture file")
        XCTAssertEqual(checks.checks.first?.id, "s/a")
    }

    func testAPictureThatBreaksTheRulesIsNotAskedAbout() throws {
        var live = session()
        let broken = Data(#"{"path":"../etc/passwd","widthPx":10,"heightPx":10,"byteCount":10}"#.utf8)
        live.margins[0].photo = try JSONDecoder().decode(LiveSessionPhoto.self, from: broken)
        let checks = ScreenshotPictureChecks(checks: [.init(sessionId: "s", marginId: "a", addedAt: start)])
        XCTAssertTrue(checks.rows(in: [live]).isEmpty)
    }

    func testRemovingAPictureKeepsAMarginWithWordsOrAVoice() {
        let live = session()
        XCTAssertEqual(ScreenshotPictureChecks.removal(for: live.margins[0]), .picture)
        XCTAssertEqual(ScreenshotPictureChecks.removal(for: live.margins[1]), .margin, "nothing would be left")
        var voiceOnly = live.margins[1]
        voiceOnly.audioPath = "SpokenMargins/live-audio/s/b.m4a"
        XCTAssertEqual(ScreenshotPictureChecks.removal(for: voiceOnly), .picture)
        var spaces = live.margins[1]
        spaces.text = "  \n"
        XCTAssertEqual(ScreenshotPictureChecks.removal(for: spaces), .margin)
    }

    func testTheSameMarginIsListedOnceAndTheListIsCapped() {
        var checks = ScreenshotPictureChecks()
        checks.add(.init(sessionId: "s", marginId: "a", addedAt: start))
        checks.add(.init(sessionId: "s", marginId: "a", addedAt: start.addingTimeInterval(5)))
        XCTAssertEqual(checks.checks.count, 1)
        for index in 0..<(ScreenshotPictureChecks.maxChecks + 10) {
            checks.add(.init(sessionId: "s", marginId: "m\(index)", addedAt: start))
        }
        XCTAssertEqual(checks.checks.count, ScreenshotPictureChecks.maxChecks)
        XCTAssertEqual(checks.checks.last?.marginId, "m\(ScreenshotPictureChecks.maxChecks + 9)", "the newest are kept")
    }

    func testTheListSurvivesTheFileAndAnEmptyListLeavesNoFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(ScreenshotPictureChecks.fileName)
        XCTAssertEqual(ScreenshotPictureChecks.load(from: url), ScreenshotPictureChecks(), "no file is an empty list")
        let checks = ScreenshotPictureChecks(checks: [.init(sessionId: "s", marginId: "a", addedAt: start)])
        try checks.save(to: url)
        XCTAssertEqual(ScreenshotPictureChecks.load(from: url), checks)
        try ScreenshotPictureChecks().save(to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(ScreenshotPictureChecks.load(from: url), ScreenshotPictureChecks(), "an unreadable file is an empty list")
    }

    func testTheSheetsWords() {
        XCTAssertEqual(ScreenshotPictureChecks.subtitle(sessionTitles: ["Rivers", "Rivers"]), "Your screenshot shortcut put them on Margins in Rivers.")
        XCTAssertEqual(ScreenshotPictureChecks.subtitle(sessionTitles: ["Rivers", "Tides"]), "Your screenshot shortcut put them on Margins in your live sessions.")
        XCTAssertEqual(ScreenshotPictureChecks.subtitle(sessionTitles: []), "Your screenshot shortcut put them on Margins in your live sessions.")
        XCTAssertEqual(ScreenshotPictureChecks.buttonTitle(removing: 0), "Keep all")
        XCTAssertEqual(ScreenshotPictureChecks.buttonTitle(removing: 1), "Remove 1 picture")
        XCTAssertEqual(ScreenshotPictureChecks.buttonTitle(removing: 3), "Remove 3 pictures")
    }
}
