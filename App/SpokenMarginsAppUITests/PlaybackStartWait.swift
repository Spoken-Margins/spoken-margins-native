import XCTest

/// How long a script waits for something that must happen and makes no claim about how fast. It only bounds a failure:
/// a wait ends as soon as the thing is true. Most journeys runs on a hosted Mac have a slow spell of a few minutes in
/// which one element query takes 5 to 17 s, so a 5 or 8 s limit fails on a single query while the app is fine (#7178).
enum JourneyWait {
    static let ceiling: TimeInterval = 60
}

/// Waits for a playback start to reach "Pause", and on a timeout says what the player showed instead (#5848).
///
/// `testPlaybackScrubberAcceptsPhysicalDrag` asserted on the waiter with no message, so when playback never started on
/// the Mac's simulator on 2026-12-05 it failed with only `XCTWaiterResult(rawValue: 2)`; the other scripts that failed
/// that night said "never reached the playing state" and no more. Neither told a start still "Preparing voice…" from
/// one the engine had given up on, which reads "Play" (#5905), so the cut's diagnosis and a cloud session had nothing
/// to go on.
extension XCUIApplication {
    /// Leads every report, so the phone-build run can tell scripts that stopped at this wait from other failures and
    /// file them as one issue: on 2026-12-05 one stalled simulator filed nine (#5849). `sm_integration_run.py` reads
    /// the same text as `START_WAIT_MARKER`.
    static let playbackStartMarker = "[start wait]"

    /// Nil once the play button reads "Pause" (and is enabled, when asked) within `timeout`; otherwise what the player
    /// showed at the timeout.
    func waitForPlaybackStart(timeout: TimeInterval, requireEnabled: Bool = false) -> String? {
        let playPause = buttons["playback.play.button"]
        let format = requireEnabled ? "label == %@ AND enabled == true" : "label == %@"
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, "Pause"), object: playPause)
        guard XCTWaiter().wait(for: [playing], timeout: timeout) != .completed else { return nil }
        return "\(Self.playbackStartMarker) \(playbackStartReport(after: timeout))"
    }

    /// The player's state in words, for a start that did not reach "Pause" in time.
    func playbackStartReport(after timeout: TimeInterval) -> String {
        let seconds = "\(Int(timeout)) s"
        let playPause = buttons["playback.play.button"]
        guard playPause.exists else { return "no play button on screen after \(seconds)" }
        let button = "the play button reads \"\(playPause.label)\"\(playPause.isEnabled ? "" : " and is disabled")"
        // PlaybackChapterRowView shows this line only while the engine's status is .starting.
        let waiting = descendants(matching: .any).matching(identifier: "playback.starting.label").firstMatch
        if waiting.exists {
            return "the start was still silent after \(seconds): the player shows \"\(waiting.label)\" and \(button)"
        }
        if playPause.label == "Pause" { return "the start reached \"Pause\" only as the \(seconds) wait ran out" }
        return "no start was waiting after \(seconds) and \(button): the start ended without sound (one the engine "
            + "gave up on, or a voice it paused, looks like this, #5905; Diagnostics' playback.state has the reason)"
    }
}
