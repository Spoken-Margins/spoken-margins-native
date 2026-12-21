import Foundation

/// The watch-face complication's one link (#5621): a tap on the Spoken Margins mark opens the Watch app with
/// `spokenmargins://watch-record`, and the app starts a spoken Margin. Foundation only and nothing else, so the Watch
/// widget extension compiles this file and no other SessionKit source.
///
/// The phone's Live Activity taps open the Watch app too (#3249). They must never start a recording, so only this exact
/// link matches: no other host, no path, no query.
public enum WatchOneTapRecord {
    public static let scheme = "spokenmargins"
    public static let host = "watch-record"

    /// The link every complication family carries.
    public static let url = URL(string: "spokenmargins://watch-record")!

    /// The widget's kind. watchOS may hand the tap over as a user activity of this type instead of the link, so the
    /// Watch app listens for both.
    public static let widgetKind = "RecordMargin"

    /// True only for `spokenmargins://watch-record`, in any case. Live-session and compact-control links, other schemes,
    /// a path after the host and a query are all refused.
    public static func matches(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host else { return false }
        guard url.path.isEmpty || url.path == "/" else { return false }
        guard url.query == nil, url.fragment == nil, url.user == nil, url.port == nil else { return false }
        return true
    }
}

/// Whether a complication tap records at once (#6707). The owner kept starting Margins by brushing the complication in
/// everyday movement, with nothing to hear: the recording ran on, drained the battery, and had to be thrown away. So the
/// one tap records only while something is going on now: the phone's item is actually playing (a paused, stale or
/// abandoned item does not count, since the owner leaves items paused with a minute of ads left), or a session runs.
/// Otherwise the tap only opens Home, which says why, and recording takes Home's own Record tap.
///
/// Plain values in, so this file stays Foundation only for the widget. `itemIsPlaying` must come from a board the Watch
/// trusts (`WatchSessionModel.nowPlayingForRecord`, which asks a reachable phone again when its "playing" is old).
public enum WatchOneTapStart: Equatable, Sendable {
    /// Record now, aimed as `WatchRecordingTarget.forOneTap` says.
    case record
    /// Record nothing: open Home with `note` showing.
    case openHome(note: String)

    public static func decide(itemIsPlaying: Bool, itemLoaded: Bool, sessionRuns: Bool) -> WatchOneTapStart {
        if itemIsPlaying || sessionRuns { return .record }
        return .openHome(note: itemLoaded ? pausedNote : idleNote)
    }

    /// Home with nothing loaded: its one button is Record.
    public static let idleNote = "Nothing is playing. Tap Record to start a Margin."
    /// Home with a paused item: its big button is "On this episode".
    public static let pausedNote = "Paused. Tap On this episode to record."
}

/// Stops a recording that has heard no voice at all (#6707): a start by accident, in a sleeve or a pocket, would
/// otherwise record until the battery ran down. Only a recording with no voice since its start is thrown away, after
/// `giveUpAfter`; once any voice is heard it is a Margin, and a Margin never ends on silence (#3650) nor has a length
/// cap (owner, 2026-12-01). Applies to every start, from the complication or from Home.
///
/// Fed the microphone's average power as the level bars read it (about eight times a second). Voice is
/// `voiceNeeded` seconds, in all, at or above `voiceDecibels`, so a single knock or rustle doesn't count.
public struct WatchSilentStart: Equatable, Sendable {
    public static let giveUpAfter: TimeInterval = 10
    /// Speech near the wrist reads about -30 to -12 dB on the Watch's recorder; a quiet room about -50 (`WatchLevelMeter`).
    public static let voiceDecibels = -35.0
    public static let voiceNeeded: TimeInterval = 0.5
    /// The most one reading counts for as voice.
    public static let longestReading: TimeInterval = 0.25
    /// A wait between readings longer than this means the app wasn't running (the wrist went down and watchOS held the
    /// app back), so the Watch can't say nothing was said meanwhile, and stops judging this recording: a Margin the
    /// listener spoke is never thrown away on a guess. Diagnostics say how often that happens.
    public static let longestGap: TimeInterval = 1.5

    public let startedAt: Date
    public private(set) var voiced: TimeInterval = 0
    /// The loudest reading so far, for Diagnostics, so the threshold can be tuned from real starts.
    public private(set) var loudest: Double?
    /// The Watch missed a stretch of the recording, so it is kept whatever was heard.
    public private(set) var lostTrack = false
    private var lastReadingAt: Date?

    public init(startedAt: Date) {
        self.startedAt = startedAt
    }

    /// Voice has been heard: the recording is a Margin and is never thrown away for silence.
    public var heardVoice: Bool { voiced >= Self.voiceNeeded }

    /// One reading of the microphone at `at`. A missing or not-a-number reading is silence.
    public mutating func hear(averagePower decibels: Double?, at: Date) {
        let since = lastReadingAt ?? startedAt
        lastReadingAt = at
        if at.timeIntervalSince(since) > Self.longestGap { lostTrack = true }
        guard let decibels, decibels.isFinite else { return }
        loudest = max(loudest ?? decibels, decibels)
        guard !heardVoice, decibels >= Self.voiceDecibels else { return }
        voiced += min(Self.longestReading, max(0, at.timeIntervalSince(since)))
    }

    /// True once `giveUpAfter` has passed with no voice and nothing missed: stop and throw the recording away.
    public func discards(now: Date) -> Bool {
        !heardVoice && !lostTrack && now.timeIntervalSince(startedAt) >= Self.giveUpAfter
    }

    /// What Home says after a recording was thrown away for silence.
    public static let discardedNote = "Nothing was heard, so that recording was thrown away."
}
