import XCTest
@testable import SessionKit

/// #5741: the desk's start-hang stacks on PR #6215 ran 64 frames of Swift runtime, AttributeGraph and SwiftUI without
/// an app frame in the part the record kept. The field keeps both ends and every app frame between them.
final class HangStackFieldTests: XCTestCase {
    private func system(_ index: Int) -> String { "#\(index) SwiftUICore LayoutProxy.size(in:) + \(index)" }

    func testEveryAppFrameDeepInTheStackIsKeptBetweenTheEnds() {
        var frames = (0..<200).map(system)
        frames[120] = "#120 SpokenMarginsApp.debug.dylib $s16SpokenMarginsApp14PlaybackScreenV4bodyQrvg + 52"
        frames[150] = "#150 SpokenMarginsApp+0x1a2b3c"
        let field = HangStackField.field(frames)
        XCTAssertTrue(field.contains("PlaybackScreenV4body"), field)
        XCTAssertTrue(field.contains("#150 SpokenMarginsApp+0x1a2b3c"), field)
        XCTAssertTrue(field.hasPrefix("#0 SwiftUICore"), "the innermost frames come first")
        XCTAssertTrue(field.hasSuffix("#199 SwiftUICore LayoutProxy.size(in:) + 199"), "the outermost frame ends it")
        XCTAssertTrue(field.contains("…112"), "the gap says how many frames it left out: \(field)")
        XCTAssertFalse(field.contains("#60 "))
    }

    func testAShortStackIsWrittenWhole() {
        let frames = ["#0 SwiftUI ViewGraph.updateOutputs + 40", "#1 SpokenMargins+0x1234"]
        XCTAssertEqual(HangStackField.field(frames), "#0 SwiftUI ViewGraph.updateOutputs + 40 | #1 SpokenMargins+0x1234")
        XCTAssertEqual(HangStackField.field([]), "none")
    }

    func testOverTheSizeTheOutermostAppFramesGoFirst() {
        let frames = (0..<256).map { "#\($0) SpokenMarginsApp.debug.dylib $s16SpokenMarginsApp\(String(repeating: "x", count: 40))\($0)" }
        let field = HangStackField.field(frames)
        XCTAssertLessThanOrEqual(field.count, HangStackField.maxLength)
        XCTAssertTrue(field.contains("x8 |"), "the app frames nearest the innermost ends are kept")
        XCTAssertTrue(field.hasSuffix("x255"))
    }

    func testOnlyTheAppsOwnImagesCountAsAppFrames() {
        XCTAssertTrue(HangStackField.isAppFrame("#3 SpokenMarginsApp+0x10"))
        XCTAssertTrue(HangStackField.isAppFrame("#3 SpokenMarginsApp.debug.dylib foo + 4"))
        XCTAssertFalse(HangStackField.isAppFrame("#3 SwiftUI foo + 4"))
        XCTAssertFalse(HangStackField.isAppFrame("#3 0x1234"))
        XCTAssertFalse(HangStackField.isAppFrame(""))
    }
}
