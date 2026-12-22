import SessionKit
import XCTest

/// The owner's 38.11 report (#6454): with an item mixed over music, the Lock Screen mic made a "double sound" and
/// recorded nothing. A start while mixing opens the app; every other start and every finish stays on the Lock Screen.
final class LiveActivityMarginStartPolicyTests: XCTestCase {
    func testOnlyAStartWhileMixingOpensTheApp() {
        let rows: [(mixes: Bool, recording: Bool, opensApp: Bool, why: String)] = [
            (true, false, true, "start while mixing: a background start can't take the mixed session"),
            (false, false, false, "start while not mixing: stays on the Lock Screen, as before"),
            (true, true, false, "finish while mixing: the recording already holds the session"),
            (false, true, false, "finish while not mixing"),
        ]
        for row in rows {
            XCTAssertEqual(
                LiveActivityMarginStartPolicy.opensAppToStart(mixesWithOtherAudio: row.mixes, isRecording: row.recording),
                row.opensApp, row.why
            )
        }
    }
}
