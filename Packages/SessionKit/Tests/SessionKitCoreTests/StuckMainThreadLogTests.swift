import Foundation
import XCTest
@testable import SessionKit

/// #5611: a stuck main thread's frames are written from the hang probe's thread and moved into the event log on the
/// next return to the front, so a freeze the watchdog ends still reaches Diagnostics.
final class StuckMainThreadLogTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("stuck-log-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func report(_ n: Int, frames: [String] = ["#0 libsystem_kernel.dylib mach_msg2_trap + 8"]) -> StuckMainThreadReport {
        StuckMainThreadReport(waitedMs: 5_000 * n, operation: n == 1 ? "" : "shareSheetOpen", report: n, frames: frames)
    }

    func testReportsSurviveANewLogOnTheSameFileAndAreTakenOnce() {
        let url = folder.appendingPathComponent("DeveloperDiagnostics/stuck-main-thread.json")
        StuckMainThreadLog(fileURL: url).append(report(1))
        StuckMainThreadLog(fileURL: url).append(report(2))

        // The app after the watchdog's kill: a new process, a new log, the same file.
        let next = StuckMainThreadLog(fileURL: url)
        XCTAssertEqual(next.takeAll(), [report(1), report(2)])
        XCTAssertEqual(next.takeAll(), [], "taken once")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testOnlyTheNewestReportsAreKept() {
        let log = StuckMainThreadLog(fileURL: folder.appendingPathComponent("stuck.json"))
        for n in 1...(StuckMainThreadLog.maxReports + 3) { log.append(report(n)) }
        XCTAssertEqual(log.takeAll().map(\.report), Array(4...(StuckMainThreadLog.maxReports + 3)))
    }

    func testUnreadableContentsAreDroppedNotFatal() throws {
        let url = folder.appendingPathComponent("stuck.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let log = StuckMainThreadLog(fileURL: url)
        XCTAssertEqual(log.takeAll(), [])
        log.append(report(1))
        XCTAssertEqual(log.takeAll(), [report(1)])
    }

    func testFieldsNameTheWaitTheOperationAndTheFramesInnermostFirst() {
        let fields = StuckMainThreadReport(
            waitedMs: 5_012, operation: "", report: 1,
            frames: ["#0 SwiftUICore AG::Graph::update + 12", "#1 UIKitCore -[UIView layoutSubviews] + 4", "#2 SpokenMarginsApp+0xb16854"]
        ).fields
        XCTAssertEqual(fields["waitedMs"], "5012")
        XCTAssertEqual(fields["operation"], "none")
        XCTAssertEqual(fields["report"], "1")
        XCTAssertEqual(fields["frameCount"], "3")
        XCTAssertEqual(fields["frames"],
                       "#0 SwiftUICore AG::Graph::update + 12 | #1 UIKitCore -[UIView layoutSubviews] + 4 | #2 SpokenMarginsApp+0xb16854")
    }

    /// Review on #5611: a deep SwiftUI stack must not push the app's own outer frames out of the record.
    func testAVeryDeepStackKeepsItsInnermostAndOutermostFramesUnderTheCap() {
        var frames = (0..<62).map { "#\($0) SwiftUICore SomeVeryLongSymbolNameThatRepeatsInALayoutLoop + \($0)" }
        frames += ["#62 SpokenMarginsApp+0x1f00", "#63 SpokenMarginsApp+0xb16854"]
        let fields = StuckMainThreadReport(waitedMs: 15_000, operation: "x", report: 2, frames: frames).fields
        let kept = fields["frames"] ?? ""
        XCTAssertLessThanOrEqual(kept.count, StuckMainThreadReport.maxFramesField)
        XCTAssertTrue(kept.hasPrefix("#0 SwiftUICore"), "the innermost frame stays")
        XCTAssertTrue(kept.hasSuffix("#62 SpokenMarginsApp+0x1f00 | #63 SpokenMarginsApp+0xb16854"), "the app's outer frames stay")
        XCTAssertTrue(kept.contains(" | … | "), "the cut is marked")
        XCTAssertEqual(fields["frameCount"], "64")
    }

    func testNoFramesSaysNone() {
        XCTAssertEqual(StuckMainThreadReport(waitedMs: 5_000, operation: "", report: 1, frames: []).fields["frames"], "none")
    }
}
