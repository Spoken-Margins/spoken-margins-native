import SessionKit
import XCTest
@testable import SpokenMarginsApp

/// #4678 Design, device conditions (burst): a double tap on Try It for 30 Seconds, or on Start Session, starts one session.
@MainActor
final class LiveSessionPracticeAppTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "live-practice-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testASecondStartWhileASessionExistsStartsNothing() throws {
        let screen = LiveSessionController(files: LiveSessionFileWorker(clock: { .distantPast }, root: root))
        screen.start(kind: .meeting, title: LiveSessionPractice.title, startPositionMs: nil, startWhere: nil)
        let first = try XCTUnwrap(screen.session)

        screen.start(kind: .meeting, title: LiveSessionPractice.title, startPositionMs: nil, startWhere: nil)
        XCTAssertEqual(screen.session?.id, first.id, "a second tap replaced the practice with another session")

        screen.discard()
        XCTAssertNil(screen.session)
        screen.start(kind: .meeting, title: "Standup", startPositionMs: nil, startWhere: nil)
        XCTAssertNotEqual(screen.session?.id, first.id, "after a discard, Start a Real Session starts a new one")
        XCTAssertEqual(screen.session?.title, "Standup")
        screen.discard()
    }
}
