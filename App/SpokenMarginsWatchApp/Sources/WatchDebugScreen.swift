#if DEBUG
import Foundation

/// Debug builds only: opens the Watch app straight on one screen with sample data, so the screens of #6525 and #6527
/// can be captured on a watchOS simulator with no paired phone. Nothing is read from or written to the real state, and
/// nothing is sent (`WatchLink` runs on the sample alone). Release builds leave this file out entirely.
///
/// Launch with the argument `-SMWatchScreen <name>`, or the environment variable `SM_WATCH_SCREEN=<name>`, for example
/// `xcrun simctl launch <watch udid> com.spokenmargins.native.watchkitapp -SMWatchScreen waiting`. The names are the
/// cases below.
enum WatchDebugScreen: String, CaseIterable {
    /// Home in a meeting session, scrolled content below the fold: Mark, Meeting clock, End.
    case home
    /// Home in an audiobook session just after a Mark was filed ("✓ at 1:10") and a place set ("1h 23m").
    case homeMarked
    /// The recording screen in a meeting: "Muted in the call?" / "Who, or what about?".
    case recordingMeeting
    /// The recording screen on the first meeting Margin: "Others may be heard." / "Use headphones on calls.".
    case recordingVoicesNote
    /// Waiting: a saved Margin, one waiting for the iPhone, a refused one, and a Mark.
    case waiting
    /// Waiting with the Delete sheet open on its first row.
    case deleteSheet
    /// "Your place" for an audiobook session.
    case place
    /// "Meeting clock" for a meeting session.
    case placeMeeting
    /// Home with no session and about 3 hours of room left.
    case storageLow
    /// Home with no session on a full Watch, after a tap on Record.
    case storageFull

    static var requested: WatchDebugScreen? {
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "-SMWatchScreen"), arguments.indices.contains(flag + 1) {
            return WatchDebugScreen(rawValue: arguments[flag + 1])
        }
        return ProcessInfo.processInfo.environment["SM_WATCH_SCREEN"].flatMap(WatchDebugScreen.init(rawValue:))
    }

    /// The screen to open above Home, if any.
    var route: WatchRoute? {
        switch self {
        case .waiting, .deleteSheet: .waiting
        case .place, .placeMeeting: .place
        case .home, .homeMarked, .recordingMeeting, .recordingVoicesNote, .storageLow, .storageFull: nil
        }
    }

    @MainActor
    func install(link: WatchLink, recorder: WatchMarginRecorder) {
        let now = Date()
        var model = WatchSessionModel()
        var ledger = WatchMarginLedger()
        var lastMarginId: String?
        var lastMarkId: String?
        var lastPlace: (sessionId: String, value: WatchPlaceValue)?
        var freeBytes: Int64? = 2_000_000_000

        switch self {
        case .home, .recordingMeeting, .recordingVoicesNote, .placeMeeting:
            _ = model.start(kind: .meeting, id: "live-sample-meeting", now: now.addingTimeInterval(-10 * 60))
        case .homeMarked, .place:
            let session = model.start(kind: .audiobook, id: "live-sample-book", now: now.addingTimeInterval(-20 * 60))
            let place = WatchPlaceValue(hours: 1, minutes: 23)
            _ = model.setClock(clockMs: place.ms, at: now.addingTimeInterval(-60), now: now)
            lastPlace = (session.id, place)
            if self == .homeMarked {
                let mark = Self.transfer("mark-sample", at: now.addingTimeInterval(-5), sessionId: session.id)
                ledger.recordMark(mark, now: now.addingTimeInterval(-5))
                _ = ledger.apply(Self.filed(mark.id, in: session.id, title: "Audiobook", positionMs: 70_000), now: now.addingTimeInterval(-2))
                lastMarkId = mark.id
            }
        case .waiting, .deleteSheet:
            let first = Self.transfer("sample-1042", at: now.addingTimeInterval(-40 * 60), durationMs: 18_000)
            ledger.record(first, fileName: "sample-1042.m4a", now: now.addingTimeInterval(-40 * 60))
            let second = Self.transfer("sample-1051", at: now.addingTimeInterval(-31 * 60), durationMs: 42_000)
            ledger.record(second, fileName: "sample-1051.m4a", now: now.addingTimeInterval(-31 * 60))
            _ = ledger.markSent(second.id, now: now.addingTimeInterval(-30 * 60))
            let refused = Self.transfer("sample-1103", at: now.addingTimeInterval(-19 * 60), durationMs: 9_000)
            ledger.record(refused, fileName: "sample-1103.m4a", now: now.addingTimeInterval(-19 * 60))
            _ = ledger.apply(Self.refusal(refused.id), now: now.addingTimeInterval(-18 * 60))
            let mark = Self.transfer("mark-sample-1110", at: now.addingTimeInterval(-12 * 60))
            ledger.recordMark(mark, now: now.addingTimeInterval(-12 * 60))
            lastMarginId = refused.id
        case .storageLow:
            freeBytes = 44_000_000
        case .storageFull:
            freeBytes = 3_000_000
        }

        link.installSample(
            ledger: ledger, model: model, lastMarginId: lastMarginId, lastMarkId: lastMarkId, lastPlace: lastPlace,
            freeBytes: freeBytes
        )
        switch self {
        case .recordingMeeting:
            recorder.showSampleRecording(target: .session, voicesNote: false, since: now.addingTimeInterval(-12))
        case .recordingVoicesNote:
            recorder.showSampleRecording(target: .session, voicesNote: true, since: now.addingTimeInterval(-4))
        case .storageFull:
            recorder.showSampleFailure(WatchStorage.fullWords)
        default:
            break
        }
    }

    private static func transfer(_ id: String, at: Date, durationMs: Int = 0, sessionId: String? = nil) -> WatchMarginTransfer {
        WatchMarginTransfer(id: id, wallStart: at, durationMs: durationMs, sessionId: sessionId)
    }

    private static func filed(_ id: String, in sessionId: String, title: String, positionMs: Int) -> WatchMarginAnswer {
        WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: WatchMarginTransfer.safeFileStem(id), sha256: "", status: .stored),
            outcome: .filed, sessionId: sessionId, filedIn: title, positionMs: positionMs
        )
    }

    private static func refusal(_ id: String) -> WatchMarginAnswer {
        WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: WatchMarginTransfer.safeFileStem(id), sha256: "", status: .stored),
            outcome: .rejected, reason: WatchMarginAnswer.deletedOrMovedWords
        )
    }
}
#endif
