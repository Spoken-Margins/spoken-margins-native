import XCTest
@testable import SessionKit

@MainActor
final class PublisherTranscriptHoldTests: XCTestCase {
    func testAWaitEndsOnlyWhenEveryLookUpAndDownloadHasEnded() async {
        let hold = PublisherTranscriptHold()
        hold.begin("a") // the feed look-up
        hold.begin("a") // the download it found
        var waited = false
        let waiter = Task { await hold.wait("a"); waited = true }
        await yield()
        hold.end("a")
        await yield()
        XCTAssertTrue(hold.isHeld("a"))
        XCTAssertFalse(waited)
        hold.end("a")
        await waiter.value
        XCTAssertFalse(hold.isHeld("a"))
    }

    func testAnotherItemIsNotHeldAndAnExtraEndChangesNothing() async {
        let hold = PublisherTranscriptHold()
        hold.begin("a")
        await hold.wait("b")
        hold.end("b")
        XCTAssertTrue(hold.isHeld("a"))
        hold.end("a")
        hold.end("a")
        hold.begin("a")
        XCTAssertTrue(hold.isHeld("a"))
    }

    private func yield() async { for _ in 0..<20 { await Task.yield() } }
}
