import Foundation

// The Watch–phone contract (#2487 slice 1b; docs/design/live-sessions/DESIGN.md section 4, WATCH.md section 3).
//
// SessionKit compiles this file for the phone, and project.yml compiles it straight into the Watch app, which doesn't
// link SessionKit. So it uses Foundation only, and holds only the wire shapes: what goes between the devices and the
// words each side shows. The Watch's own state machines are in `WatchContractState.swift`, compiled the same way.
//
// Lanes (DESIGN section 4 point 4):
// - the sure lane: `transferUserInfo` for messages and answers, `transferFile` for audio. Every message goes here.
// - the fast lane: `sendMessage` with a reply, when the Watch app is in front and the phone is reachable. A speed-up
//   that wakes the phone app and measures the clock; never the only copy. It carries details, never audio.
// - the state board: application context, the phone's latest view of the session.

/// The contract's constants.
public enum WatchContract {
    /// Version 2 is slice 1b. The Watch build before it (version 1) sent only the file and read three context keys.
    public static let version = 2
    /// A `WatchEnvelope` travels as JSON data under this key, in `sendMessage` and `transferUserInfo` dictionaries.
    public static let envelopeKey = "smWatchEnvelope"
    /// A `WatchPhoneReply` travels as JSON data under this key in a fast-lane reply.
    public static let replyKey = "smPhoneReply"
    /// The `WatchBoard` travels as JSON data under this key in the application context.
    public static let boardKey = "smWatchBoard"
    /// No answer by then: the Watch says "Waiting for iPhone" (DESIGN default 14).
    public static let waitingAfter: TimeInterval = 15
    /// An unanswered Margin that WatchConnectivity no longer holds is sent again after this (DESIGN default 14).
    public static let retryAfter: TimeInterval = 10 * 60
    /// The longest wait between sends of a Margin the phone never answers (#6551).
    public static let longestRetryAfter: TimeInterval = 2 * 60 * 60

    /// How long to wait after the `unansweredSends`th send with no answer: 10, 20, 40, 80, then 120 minutes (#6551).
    public static func retryDelay(unansweredSends: Int) -> TimeInterval {
        let doublings = min(max(unansweredSends, 1) - 1, 8)
        return min(retryAfter * TimeInterval(1 << doublings), longestRetryAfter)
    }
    /// Resume undoes an End for this long (DESIGN section 2 point 6).
    public static let resumeWindow: TimeInterval = 10 * 60
    /// With the phone out of reach, a board older than this is shown "as of" its time (WATCH.md 2.3).
    public static let staleBoardAfter: TimeInterval = 60
    /// A clock measurement older than this isn't used (WATCH.md 3.5 point 4).
    public static let offsetMaxAge: TimeInterval = 24 * 60 * 60
    /// A round trip slower than this measures the clock too loosely to keep.
    public static let offsetMaxRoundTrip: TimeInterval = 10
    /// An offset larger than this is shown in the evidence (WATCH.md 3.5 point 5).
    public static let offsetWorthShowing: TimeInterval = 2
    /// Seconds as whole milliseconds that never trap: not-a-number and negative read as 0, and a huge value stops at
    /// `Int32.max` (about 24 days), because `Int` on the Watch can be 32 bits wide (#2964).
    public static func milliseconds(seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int((min(seconds * 1_000, Double(Int32.max))).rounded())
    }
    /// A transport command older than this, by the phone's clock, is dropped (#3494).
    public static let transportMaxAge: TimeInterval = 10
    /// How long a filed Margin's "Filed in…" takes the top of the first screen, in place of the item's title (#3494).
    public static let filedIsNewsFor: TimeInterval = 30
    /// With the phone out of reach, a now-playing line older than this is not shown (#3494).
    public static let nowPlayingStaleAfter: TimeInterval = 60
    /// A paused item stops being the Watch's item this long after the phone paused it, reachable phone or not (#6708): the
    /// Watch drops "On this episode" and its player, and Record and the complication's tap go to the session. The same
    /// time as the phone's card for a pause the listener made (`LiveActivityLifecycle.pausedIdleLimit`), so the two go
    /// together; the Watch works it out from the board itself because a suspended phone sends nothing when its card goes.
    /// A pause a call caused keeps the phone's card thirty minutes, but the board doesn't say why the item paused, so the
    /// Watch drops it after five all the same: the risk here is a Margin recorded by accident, and the listener resumes
    /// from the phone after a call.
    public static let pausedItemShownFor: TimeInterval = 5 * 60
    /// With the phone in reach, a "playing" board older than this, by when the phone made it, is asked about again before
    /// Record aims a Margin by it, and while the Watch app is in front: the phone sends a board only when something changes,
    /// so an old one may come from a phone app that has since crashed or been ended (#6523).
    public static let playingBoardRecheckAfter: TimeInterval = 30
    /// How long Record waits for the phone's answer to that question before treating the old board as unknown (#6523).
    public static let playingBoardRecheckWait: TimeInterval = 2
    /// A named session nobody ends closes itself this long after its start (DESIGN section 2 point 8).
    public static let autoEndAfter: TimeInterval = 8 * 60 * 60
}

/// A session's kind: the same four as the phone's `ElsewhereKind` (raw values match).
public enum WatchSessionKind: String, Codable, CaseIterable, Sendable {
    case meeting
    case audiobook
    case paper
    case other

    /// The kind button's label, and the kind's name in a title the listener didn't type.
    public var label: String {
        switch self {
        case .meeting: "Meeting"
        case .audiobook: "Audiobook"
        case .paper: "Paper book"
        case .other: "Lecture, video or something else"
        }
    }

    /// The order the Watch lists the kinds in: the phone's start screen's (`ElsewhereKind.shownOrder`, #5628).
    public static let shownOrder: [WatchSessionKind] = [.audiobook, .paper, .meeting, .other]

    /// The name a session started on the Watch gets: the kind's name, and "Live session" for the fourth kind, whose full
    /// name is too long for a title (#5628 Design, Default 8).
    public var sessionTitle: String {
        self == .other ? "Live session" : label
    }

    /// The placing hint shown while recording (DESIGN section 2 point 9, Watch short forms).
    public var hint: String {
        switch self {
        case .meeting: "Who, or what about? \u{201C}Johnny, on the budget\u{201D}"
        case .audiobook: "Where are you? \u{201C}chapter 5\u{201D}"
        case .paper: "Which page? \u{201C}page 118\u{201D}"
        case .other: "What was just said?"
        }
    }

    /// The two lines under the recording clock while a Margin for the session records (#6527). A meeting asks about the
    /// call's mute first, because a Watch Margin spoken into an open call is heard by everyone in it; the example name
    /// stays on the phone. On the first meeting Margin on this Watch both lines are the one-time note about other voices
    /// instead (DESIGN Default 12; the owner's own call, 2026-11-12, held only his voice because it played through his
    /// headphones). The other kinds keep their hint, as one line with no second.
    public func hintLines(firstMeetingMargin: Bool) -> (first: String, second: String?) {
        switch self {
        case .meeting:
            firstMeetingMargin ? (Self.voicesNoteFirst, Self.voicesNoteSecond) : (Self.mutedQuestion, "Who, or what about?")
        case .audiobook, .paper, .other:
            (hint, nil)
        }
    }

    /// The meeting hint's first line (#6527, DESIGN Default 13).
    public static let mutedQuestion = "Muted in the call?"
    /// The one-time note about other voices (#6527, DESIGN Default 12).
    public static let voicesNoteFirst = "Others may be heard."
    public static let voicesNoteSecond = "Use headphones on calls."

    /// True when the session kind's hint lines are the voices note: shown only for a meeting, and only until the first
    /// meeting Margin on this Watch has ended while the note was on screen.
    public func showsVoicesNote(alreadyShown: Bool) -> Bool {
        self == .meeting && !alreadyShown
    }

    /// Paper books have no time to set from the Watch: the phone's place field sets only the start page, and the app has
    /// no mid-session page checkpoint (#6527, item 4, struck in part).
    public var hasWatchPlaceField: Bool { self != .paper }

    /// The Your place row's and screen's name: a meeting's place is its clock.
    public var placeFieldTitle: String { self == .meeting ? "Meeting clock" : "Your place" }
}

/// The device that started a session, which decides its start and kind (WATCH.md 3.1).
public enum WatchDevice: String, Codable, Sendable {
    case phone
    case watch
}

/// The Watch's quick choices for "when did it end?" (#2709): the same as the phone's `LiveSessionEnd.quickChoices`, kept
/// here because the Watch target compiles only this file and `WatchContractState.swift`.
public enum WatchEndChoice: Equatable, Sendable {
    case now
    case minutesAgo(Int)

    /// A stopped time within this many seconds of the tap is "now": no second time is kept.
    public static let sameInstant: TimeInterval = 1

    public var label: String {
        switch self {
        case .now: "Now"
        case .minutesAgo(60): "1 hour ago"
        case let .minutesAgo(minutes): "\(minutes) minutes ago"
        }
    }

    public func date(tappedAt: Date) -> Date {
        switch self {
        case .now: tappedAt
        case let .minutesAgo(minutes): tappedAt.addingTimeInterval(-Double(max(0, minutes)) * 60)
        }
    }

    /// Now, 5, 15 and 30 minutes and an hour ago, leaving out any that fall before the session began.
    public static func choices(startedAt: Date, tappedAt: Date) -> [WatchEndChoice] {
        [.now, .minutesAgo(5), .minutesAgo(15), .minutesAgo(30), .minutesAgo(60)].filter { $0.date(tappedAt: tappedAt) >= startedAt }
    }
}

/// A session as the two devices describe it to each other: id, kind, title, owner device and start
/// (DESIGN section 9, changes point 11). Times are by the clock of the device that sent it.
public struct WatchSessionInfo: Codable, Equatable, Sendable {
    public var id: String
    public var kind: WatchSessionKind
    public var title: String
    public var owner: WatchDevice
    public var startedAt: Date
    public var startPositionMs: Int?
    /// When the session ended as far as the Resume window is concerned: when the End was heard.
    public var endedAt: Date?
    /// When the listener said it stopped, when that was earlier than `endedAt` (#2709): "I stopped 15 minutes ago". Nil
    /// when they ended it at once. Optional, so a message from an earlier build still decodes.
    public var stoppedAt: Date?

    /// The end the listener sees: "Ended 14:05" is when it stopped, not when End was tapped.
    public var shownEnd: Date? { stoppedAt ?? endedAt }

    public init(
        id: String, kind: WatchSessionKind, title: String, owner: WatchDevice, startedAt: Date, startPositionMs: Int? = nil,
        endedAt: Date? = nil, stoppedAt: Date? = nil
    ) {
        self.stoppedAt = stoppedAt
        self.id = id
        self.kind = kind
        self.title = title
        self.owner = owner
        self.startedAt = startedAt
        self.startPositionMs = startPositionMs
        self.endedAt = endedAt
    }

    /// "Budget meeting", or the kind's name when it has no title.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? kind.sessionTitle : trimmed
    }
}

/// What the phone's player has loaded, as the Watch shows it (#3494). Times are by the phone's clock.
public struct WatchNowPlaying: Codable, Equatable, Sendable {
    public var itemId: String
    /// The item's title, for the Watch's first screen.
    public var title: String
    public var isPlaying: Bool
    /// Where the item was at `positionAt`.
    public var positionMs: Int
    public var positionAt: Date
    /// How fast the position moves while playing. 0 means it doesn't: text read aloud has no media time (#3494).
    public var rate: Double
    /// The file the phone plays, whose clock `positionMs` is on: a spoken note's Shorter pauses version runs on its own
    /// (#4779). Optional, so a board from the build before it still decodes. The Watch hands it back with a Margin.
    public var mediaFile: String?

    public init(
        itemId: String, title: String, isPlaying: Bool, positionMs: Int, positionAt: Date, rate: Double = 1, mediaFile: String? = nil
    ) {
        self.itemId = itemId
        self.title = title
        self.isPlaying = isPlaying
        self.positionMs = positionMs
        self.positionAt = positionAt
        self.rate = rate
        self.mediaFile = mediaFile
    }

    /// Where the item is at `time` (phone clock): moving on at its rate while it plays, never before `positionAt`.
    public func position(at time: Date) -> Int {
        guard isPlaying, time > positionAt else { return max(0, positionMs) }
        let advanced = WatchContract.milliseconds(seconds: time.timeIntervalSince(positionAt) * max(0, rate))
        return max(0, positionMs.addingReportingOverflow(advanced).overflow ? Int.max : positionMs + advanced)
    }
}

/// A transport command from the Watch for the item the phone is playing (#3494). The phone runs it through the same
/// compact command path as the Lock Screen and the Live Activity. It travels on the fast lane only and goes stale
/// quickly (`WatchContract.transportMaxAge`): a skip that reached the phone minutes late would be a surprise.
public enum WatchTransport: String, Codable, CaseIterable, Sendable {
    case play
    case pause
    case skipBack
    case skipForward
    /// A silent mark on what the phone plays (#6854). A phone that predates it drops the message.
    case markPlace
}

/// A Watch Margin the listener aimed at the item the phone is playing, not at the running session (#3494). Optional in
/// the contract, so the Watch build before it, which never sends one, files as it always did.
public struct WatchItemTarget: Codable, Equatable, Sendable {
    public var itemId: String
    /// Where the item stood when the Watch started recording, as the Watch worked it out from the board (moving on at the
    /// item's rate while it played). The phone prefers its own record of playing and uses this when that is missing.
    public var positionMs: Int?
    /// The file whose clock `positionMs` is on, as the board named it (#4779). Nil from a Watch build before it.
    public var mediaFile: String?

    public init(itemId: String, positionMs: Int? = nil, mediaFile: String? = nil) {
        self.itemId = itemId
        self.positionMs = positionMs
        self.mediaFile = mediaFile
    }
}

/// The phone's latest view, sent as the application context and in every fast-lane reply (WATCH.md 3.4 point 1).
/// Times are by the phone's clock.
public struct WatchBoard: Codable, Equatable, Sendable {
    /// The running named session, if any.
    public var running: WatchSessionInfo?
    /// The most recent named session that ended within `resumeWindow` and isn't saved yet, while nothing runs: the
    /// Watch offers Resume for it.
    public var recentlyEnded: WatchSessionInfo?
    /// Why the phone ended sessions the Watch started, by session id, in plain words: "Lecture ended at 10:20, when
    /// you started Meeting on iPhone". Kept for half a day.
    public var endNotes: [String: String]
    /// The phone's clock when it made this board.
    public var phoneTime: Date
    /// The item the phone has loaded, if any (#3494). Optional, so a board from an earlier build still decodes and an
    /// earlier Watch ignores it.
    public var nowPlaying: WatchNowPlaying?

    public init(
        running: WatchSessionInfo? = nil, recentlyEnded: WatchSessionInfo? = nil, endNotes: [String: String] = [:], phoneTime: Date,
        nowPlaying: WatchNowPlaying? = nil
    ) {
        self.running = running
        self.recentlyEnded = recentlyEnded
        self.endNotes = endNotes
        self.phoneTime = phoneTime
        self.nowPlaying = nowPlaying
    }

    private enum CodingKeys: String, CodingKey {
        case running, recentlyEnded, endNotes, phoneTime, nowPlaying
    }

    /// `endNotes` reads as empty when absent (#6549): a board without notes means none, not an unreadable board.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            running: try container.decodeIfPresent(WatchSessionInfo.self, forKey: .running),
            recentlyEnded: try container.decodeIfPresent(WatchSessionInfo.self, forKey: .recentlyEnded),
            endNotes: try container.decodeIfPresent([String: String].self, forKey: .endNotes) ?? [:],
            phoneTime: try container.decode(Date.self, forKey: .phoneTime),
            nowPlaying: try container.decodeIfPresent(WatchNowPlaying.self, forKey: .nowPlaying)
        )
    }
}

/// The Watch's clock against the phone's, measured on a fast-lane round trip (WATCH.md 3.5).
public struct WatchClockStamp: Codable, Equatable, Sendable {
    /// The Watch's clock minus the phone's, in seconds. Positive when the Watch runs ahead.
    public var offset: TimeInterval
    /// When it was measured, by the Watch's clock.
    public var measuredAt: Date

    public init(offset: TimeInterval, measuredAt: Date) {
        self.offset = offset
        self.measuredAt = measuredAt
    }

    /// Measures it from one round trip: the Watch sent at `sentAt` and heard back at `receivedAt` (its clock), and
    /// the phone said `phoneTime` in between. Nil when the round trip was too slow, or went backwards, to trust.
    public static func measure(sentAt: Date, phoneTime: Date, receivedAt: Date) -> WatchClockStamp? {
        let roundTrip = receivedAt.timeIntervalSince(sentAt)
        guard roundTrip >= 0, roundTrip <= WatchContract.offsetMaxRoundTrip else { return nil }
        let midpoint = sentAt.addingTimeInterval(roundTrip / 2)
        return WatchClockStamp(offset: midpoint.timeIntervalSince(phoneTime), measuredAt: receivedAt)
    }

    /// Usable for a moment by the Watch's clock: measured within a day of it.
    public func isFresh(at time: Date) -> Bool {
        abs(time.timeIntervalSince(measuredAt)) <= WatchContract.offsetMaxAge
    }
}

/// A spoken Margin recorded on the Apple Watch (#2487). The Watch sends the audio with `WCSession.transferFile` and
/// this as its metadata, and the same details on the fast lane; the phone files it by `LiveSessionFiling`.
public struct WatchMarginTransfer: Codable, Equatable, Sendable {
    /// The metadata keys.
    public enum Key {
        public static let kind = "kind"
        public static let id = "id"
        /// Seconds since 1970, a Double.
        public static let wallStart = "wallStart"
        /// Seconds, a Double.
        public static let duration = "duration"
        public static let kindValue = "watchMargin"
        // Slice 1b. The Watch build before it sent none of these.
        public static let sessionId = "sessionId"
        /// Seconds, a Double: the Watch's clock minus the phone's.
        public static let clockOffset = "clockOffset"
        /// Seconds since 1970, a Double: when the offset was measured, by the Watch's clock.
        public static let clockMeasuredAt = "clockMeasuredAt"
        public static let sha256 = "sha256"
        public static let attempt = "attempt"
        // #3494. Absent from a Watch Margin aimed at the session, and from every build before it.
        public static let targetItemId = "targetItemId"
        public static let targetPositionMs = "targetPositionMs"
        public static let targetMediaFile = "targetMediaFile"
        // #6695. Absent unless the Watch paused the phone's item for this Margin and the listener tapped Done.
        public static let resumesItemId = "resumesItemId"
    }

    public var id: String
    /// When recording started, by the Watch's clock.
    public var wallStart: Date
    public var durationMs: Int
    /// The session the Watch says it was taken in. Nil with no session, so the phone files it by time.
    public var sessionId: String?
    /// The Watch's latest clock measurement when it was recorded.
    public var clock: WatchClockStamp?
    /// The Watch's checksum of the recording, lower-case hex. Empty when the sender didn't compute one.
    public var sha256: String
    /// 1 for the first send, rising with each retry.
    public var attempt: Int
    /// Set when the listener chose "On this episode": the Margin belongs on that item, not in the running session (#3494).
    public var itemTarget: WatchItemTarget?
    /// The item the Watch paused when this Margin began, set when the listener tapped Done: the phone plays it again
    /// when it hears the Margin ended, if nothing moved since (#6695, `WatchMarginResumeHold`). Nil after Discard, when
    /// the Watch paused nothing, and from every Watch build before it.
    public var resumesItemId: String?

    public init(
        id: String, wallStart: Date, durationMs: Int, sessionId: String? = nil, clock: WatchClockStamp? = nil, sha256: String = "",
        attempt: Int = 1, itemTarget: WatchItemTarget? = nil, resumesItemId: String? = nil
    ) {
        self.id = id
        self.wallStart = wallStart
        self.durationMs = durationMs
        self.sessionId = sessionId
        self.clock = clock
        self.sha256 = sha256
        self.attempt = attempt
        self.itemTarget = itemTarget
        self.resumesItemId = resumesItemId
    }

    private enum CodingKeys: String, CodingKey {
        case id, wallStart, durationMs, sessionId, clock, sha256, attempt, itemTarget, resumesItemId
    }

    /// Reads what slice 1a wrote beside a landed file too, which had only the first three fields.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            wallStart: try container.decode(Date.self, forKey: .wallStart),
            durationMs: try container.decode(Int.self, forKey: .durationMs),
            sessionId: try container.decodeIfPresent(String.self, forKey: .sessionId),
            clock: try container.decodeIfPresent(WatchClockStamp.self, forKey: .clock),
            sha256: try container.decodeIfPresent(String.self, forKey: .sha256) ?? "",
            attempt: try container.decodeIfPresent(Int.self, forKey: .attempt) ?? 1,
            itemTarget: try container.decodeIfPresent(WatchItemTarget.self, forKey: .itemTarget),
            resumesItemId: try container.decodeIfPresent(String.self, forKey: .resumesItemId)
        )
    }

    /// Reads the metadata the Watch sent. Nil when it isn't a Watch Margin or a field is missing.
    public init?(metadata: [String: Any]?) {
        guard let metadata,
              metadata[Key.kind] as? String == Key.kindValue,
              let id = (metadata[Key.id] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
              let start = (metadata[Key.wallStart] as? NSNumber)?.doubleValue, start.isFinite, start > 0 else { return nil }
        let seconds = (metadata[Key.duration] as? NSNumber)?.doubleValue ?? 0
        let sessionId = (metadata[Key.sessionId] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var clock: WatchClockStamp?
        if let offset = (metadata[Key.clockOffset] as? NSNumber)?.doubleValue, offset.isFinite,
           let measured = (metadata[Key.clockMeasuredAt] as? NSNumber)?.doubleValue, measured.isFinite, measured > 0 {
            clock = WatchClockStamp(offset: offset, measuredAt: Date(timeIntervalSince1970: measured))
        }
        var itemTarget: WatchItemTarget?
        if let itemId = (metadata[Key.targetItemId] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !itemId.isEmpty {
            let file = (metadata[Key.targetMediaFile] as? String).flatMap { $0.isEmpty ? nil : $0 }
            itemTarget = WatchItemTarget(
                itemId: itemId, positionMs: (metadata[Key.targetPositionMs] as? NSNumber)?.intValue.nonNegative, mediaFile: file)
        }
        self.init(
            id: id,
            wallStart: Date(timeIntervalSince1970: start),
            durationMs: WatchContract.milliseconds(seconds: seconds),
            sessionId: sessionId?.isEmpty == false ? sessionId : nil,
            clock: clock,
            sha256: (metadata[Key.sha256] as? String) ?? "",
            attempt: max(1, (metadata[Key.attempt] as? NSNumber)?.intValue ?? 1),
            itemTarget: itemTarget,
            resumesItemId: (metadata[Key.resumesItemId] as? String)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// Only property-list values, so WatchConnectivity accepts it.
    public var metadata: [String: Any] {
        var metadata: [String: Any] = [
            Key.kind: Key.kindValue,
            Key.id: id,
            Key.wallStart: wallStart.timeIntervalSince1970,
            Key.duration: Double(durationMs) / 1_000,
            Key.attempt: attempt
        ]
        if let sessionId { metadata[Key.sessionId] = sessionId }
        if let clock {
            metadata[Key.clockOffset] = clock.offset
            metadata[Key.clockMeasuredAt] = clock.measuredAt.timeIntervalSince1970
        }
        if !sha256.isEmpty { metadata[Key.sha256] = sha256 }
        if let itemTarget {
            metadata[Key.targetItemId] = itemTarget.itemId
            if let position = itemTarget.positionMs { metadata[Key.targetPositionMs] = position }
            if let file = itemTarget.mediaFile { metadata[Key.targetMediaFile] = file }
        }
        if let resumesItemId { metadata[Key.resumesItemId] = resumesItemId }
        return metadata
    }

    /// The Margin's id in the live session. One transfer is one Margin, however often it arrives.
    public var marginId: String { "watch-\(id)" }

    /// Where the phone keeps the recording, named the way its Margin recorder names a spoken Margin.
    public var audioPath: String { "SpokenMargins/interjections/watch-\(Self.safeFileStem(id)).m4a" }

    /// The id as the phone's inbox names it, and as its receipt answers it.
    public var captureId: String { Self.safeFileStem(id) }

    public static func safeFileStem(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let stem = String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return String(stem.prefix(80))
    }
}

/// Phone to Watch: what happened to a transferred Margin's bytes.
public struct WatchMarginReceipt: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        /// Stored durably on the phone for the first time.
        case stored
        /// Already stored; nothing new was imported.
        case duplicate
        /// The file's size didn't match: the transfer was cut short. Send it again.
        case incomplete
        /// The size matched but the bytes didn't. Send it again.
        case checksumMismatch
    }

    public var captureId: String
    public var sha256: String
    public var status: Status

    public init(captureId: String, sha256: String, status: Status) {
        self.captureId = captureId
        self.sha256 = sha256
        self.status = status
    }

    /// The phone holds these exact bytes, so the Watch may let them go.
    public var confirmsDelivery: Bool {
        status == .stored || status == .duplicate
    }
}

/// The phone's answer to a Watch Margin (DESIGN section 4 point 3), sent after the recording is stored and filed:
/// filed, with the session's name and position; already filed; or rejected, with the reason in plain words. It
/// carries the inbox's `WatchMarginReceipt`, so the Watch can let go of exactly those bytes.
public struct WatchMarginAnswer: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Equatable, Sendable {
        case filed
        case alreadyFiled
        case rejected
    }

    /// The `transferUserInfo` key the answer travels under, as JSON data.
    public static let userInfoKey = "watchMarginAnswer"

    public var receipt: WatchMarginReceipt
    public var outcome: Outcome
    public var sessionId: String?
    /// "Budget meeting", "a quick session", or "this episode" (a Margin written onto the item the phone was playing;
    /// phones before #6552 also said "what was playing").
    public var filedIn: String?
    /// How far into the session it was taken.
    public var positionMs: Int?
    public var reason: String?

    public init(receipt: WatchMarginReceipt, outcome: Outcome, sessionId: String? = nil, filedIn: String? = nil, positionMs: Int? = nil, reason: String? = nil) {
        self.receipt = receipt
        self.outcome = outcome
        self.sessionId = sessionId
        self.filedIn = filedIn
        self.positionMs = positionMs
        self.reason = reason
    }

    /// `filedIn` for a Margin the phone wrote onto the item its player was playing, the words of the Watch's own
    /// "On this episode" button (#3494, #6552).
    public static let thisEpisode = "this episode"
    /// `filedIn` for a quick session.
    public static let quickSession = "a quick session"

    /// The phone has no room to keep the recording (#6551). The Watch keeps it, with Retry and Delete.
    public static let notStoredWords = "iPhone full. Free space, then Retry."
    /// The phone has a recording by this id with other bytes; the Watch keeps its own.
    public static let differentCopyWords = "Your iPhone has a different copy of this Margin."
    /// The phone filed this Margin once but no longer has its recording, and filing it again could bring back a Margin
    /// the listener deleted (#6532). The Watch keeps its copy, with Retry and Delete.
    public static let notOnIPhoneWords = "Your iPhone no longer has this Margin."
    /// The phone recorded this Margin's id as gone from its session. That happens when the listener deletes it, deletes
    /// its session, or moves it onto an item (`LiveSessionFileWorker.removeMovedMargins`), and the phone's session store
    /// cannot tell which: the item's copy lives only in the app's database, under a new id. So the words are true for all
    /// three, and the Watch keeps its copy, with Retry and Delete (#6532).
    public static let deletedOrMovedWords = "This Margin was deleted or moved on your iPhone."

    /// The Watch may delete its copy only after this. The phone says "filed" or "already filed" only when it holds
    /// these exact bytes in its recordings folder (#6532).
    public var confirmsFiled: Bool { receipt.confirmsDelivery && outcome != .rejected }

    /// "Filed in Budget meeting, about 1:10". Only ever built from the phone's answer.
    public var filedWords: String? {
        guard confirmsFiled else { return nil }
        let place = filedIn?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var words = "Filed in \(place.isEmpty ? "your iPhone" : place)"
        if let positionMs, filedIn != Self.quickSession { words += ", about \(WatchContractFormat.clock(ms: positionMs))" }
        return words
    }
}

/// A message from the Watch (WATCH.md 3.3).
public enum WatchMessage: Codable, Equatable, Sendable {
    /// Sent when the Watch app opens: the ids of every Margin it still holds. The phone answers with the board and
    /// an answer for each id it already filed.
    case hello(holding: [String])
    case sessionStart(WatchSessionInfo)
    /// The Watch ended a session, by its clock. When the phone owns the session this is a request to end it.
    /// `stoppedAt` is when the listener said it stopped, if earlier than `endedAt` (#2709).
    case sessionEnd(id: String, endedAt: Date, stoppedAt: Date? = nil)
    /// Resume within `resumeWindow` of an End: the same session runs again.
    case sessionResume(id: String)
    /// A Margin's details on the fast lane, ahead of its file.
    case marginDetails(WatchMarginTransfer)
    /// The listener deleted a waiting Margin on the Watch: a copy that arrives later is refused.
    case withdraw(id: String)
    /// Play, pause or skip the item the phone is playing (#3494). Fast lane only; stale ones are dropped.
    case transport(WatchTransport)
    /// The Watch's record of launches, failures and unclean endings (#3506), for the phone's Diagnostics export. A
    /// phone build before this one can't decode the case and drops the whole message, which is harmless.
    case diagnostics(WatchDiagnosticsReport)
    /// A Mark: a moment with no words, tapped on the Watch while a session runs (#6527). It carries the id, the time,
    /// the session and the clock like a spoken Margin, with no recording (`durationMs` 0, no checksum). The phone files
    /// it into the session as a blind Margin and answers as for a Margin. A phone build before this one can't decode the
    /// case and drops it: the Watch keeps it waiting, with Retry and Delete.
    case mark(WatchMarginTransfer)
    /// "Your place" set on the Watch (#6527): the session's source was at `clockMs` at `at` (the Watch's clock, the first
    /// crown turn). The phone sets the session's clock from it as the Session pane's Set does. A phone build before this
    /// one drops it, and the clock is simply not set.
    case sessionClock(id: String, at: Date, clockMs: Int)
}

/// What travels: the message, the contract version, the Watch's clock at sending, and a counter that only rises.
public struct WatchEnvelope: Codable, Equatable, Sendable {
    public var v: Int
    public var seq: Int
    public var sentAt: Date
    public var clock: WatchClockStamp?
    public var message: WatchMessage

    public init(v: Int = WatchContract.version, seq: Int, sentAt: Date, clock: WatchClockStamp?, message: WatchMessage) {
        self.v = v
        self.seq = seq
        self.sentAt = sentAt
        self.clock = clock
        self.message = message
    }

    public var dictionary: [String: Any] {
        guard let data = try? WatchContractCoding.encoder.encode(self) else { return [:] }
        return [WatchContract.envelopeKey: data]
    }

    public init?(dictionary: [String: Any]) {
        guard let data = dictionary[WatchContract.envelopeKey] as? Data,
              let decoded = try? WatchContractCoding.decoder.decode(WatchEnvelope.self, from: data) else { return nil }
        self = decoded
    }
}

/// The phone's fast-lane reply: its clock, the board, and answers for Margins it already filed.
public struct WatchPhoneReply: Codable, Equatable, Sendable {
    public var phoneTime: Date
    public var board: WatchBoard
    public var answers: [WatchMarginAnswer]

    public init(phoneTime: Date, board: WatchBoard, answers: [WatchMarginAnswer] = []) {
        self.phoneTime = phoneTime
        self.board = board
        self.answers = answers
    }

    public var dictionary: [String: Any] {
        guard let data = try? WatchContractCoding.encoder.encode(self) else { return [:] }
        return [WatchContract.replyKey: data]
    }

    /// The reply with the answers a filing pass just made added (#6552): the fast lane then carries an episode
    /// placement's own "filed", not only what `applyWatch` read back. A pass answer replaces a reply answer for the
    /// same capture, since it was made first-hand; the rest keep their order.
    public func adding(_ passAnswers: [WatchMarginAnswer]) -> WatchPhoneReply {
        guard !passAnswers.isEmpty else { return self }
        var latest: [String: WatchMarginAnswer] = [:]
        for answer in passAnswers { latest[answer.receipt.captureId] = answer }
        var merged: [WatchMarginAnswer] = []
        var seen = Set<String>()
        for answer in answers + passAnswers {
            let id = answer.receipt.captureId
            guard seen.insert(id).inserted else { continue }
            merged.append(latest[id] ?? answer)
        }
        var reply = self
        reply.answers = merged
        return reply
    }

    public init?(dictionary: [String: Any]) {
        guard let data = dictionary[WatchContract.replyKey] as? Data,
              let decoded = try? WatchContractCoding.decoder.decode(WatchPhoneReply.self, from: data) else { return nil }
        self = decoded
    }
}

extension WatchBoard {
    /// Reads the board from an application context.
    public init?(context: [String: Any]) {
        guard let data = context[WatchContract.boardKey] as? Data,
              let decoded = try? WatchContractCoding.decoder.decode(WatchBoard.self, from: data) else { return nil }
        self = decoded
    }

    public var encoded: Data? { try? WatchContractCoding.encoder.encode(self) }
}

extension WatchMarginAnswer {
    public var userInfo: [String: Any] {
        guard let data = try? WatchContractCoding.encoder.encode(self) else { return [:] }
        return [Self.userInfoKey: data]
    }

    public init?(userInfo: [String: Any]) {
        guard let data = userInfo[Self.userInfoKey] as? Data,
              let decoded = try? WatchContractCoding.decoder.decode(WatchMarginAnswer.self, from: data) else { return nil }
        self = decoded
    }
}

extension WatchEnvelope {
    /// When the Watch sent it, by the phone's clock, using the clock measurement it carried.
    public var sentAtOnPhoneClock: Date {
        guard let clock else { return sentAt }
        return sentAt.addingTimeInterval(-clock.offset)
    }

    /// A transport command still worth running at `now` (the phone's clock): not older than `transportMaxAge`, and not
    /// from the future by more than a second of clock noise.
    public func transportIsFresh(now: Date) -> Bool {
        let age = now.timeIntervalSince(sentAtOnPhoneClock)
        return age <= WatchContract.transportMaxAge && age >= -2
    }
}

private extension Int {
    var nonNegative: Int? { self >= 0 ? self : nil }
}

/// One JSON coding for the contract on both devices: dates as seconds since 1970, which keeps fractions.
public enum WatchContractCoding {
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

/// Times as the Watch and the phone say them.
public enum WatchContractFormat {
    /// "1:10" or "1:02:03".
    public static func clock(ms: Int) -> String {
        let seconds = max(0, ms) / 1_000
        return seconds >= 3_600
            ? String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// "12 minutes 30 seconds", for VoiceOver (#6552).
    public static func spokenClock(ms: Int) -> String {
        let seconds = max(0, ms) / 1_000
        func unit(_ count: Int, _ name: String) -> String { "\(count) \(name)\(count == 1 ? "" : "s")" }
        var parts: [String] = []
        if seconds >= 3_600 { parts.append(unit(seconds / 3_600, "hour")) }
        if seconds >= 60 { parts.append(unit(seconds / 60 % 60, "minute")) }
        parts.append(unit(seconds % 60, "second"))
        return parts.joined(separator: " ")
    }

    /// "14:05", in the device's time zone.
    public static func timeOfDay(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

// MARK: The Watch recording screen (#6527)

/// How much room the Watch has left for recordings, and what Home says about it (#6527, item 1). A pure function of
/// the free bytes the Watch app reads, so the thresholds and the words are host-tested.
///
/// The estimate of time left assumes the recorder's settings (AAC, 22.05 kHz mono, medium quality) come to about
/// 32 kbit/s, 4 KB a second. That is a calculation, not a measurement; the Owner check on the issue can move it.
public enum WatchStorage {
    /// Below this, Home warns in the status slot: about 3.5 hours of recording at the estimated rate.
    public static let warnBelowBytes: Int64 = 50_000_000
    /// Below this, Record draws dimmed and a tap records nothing: about 20 minutes at the estimated rate.
    public static let refuseBelowBytes: Int64 = 5_000_000
    /// The recorder's estimated bytes per second.
    public static let bytesPerSecond: Int64 = 4_000
    /// How often Home's once-a-second redraw may read the free space again, besides activation and each Stop.
    public static let rereadAfter: TimeInterval = 60

    public enum Level: Equatable, Sendable {
        /// Room enough, or the free space couldn't be read (nothing is said on a guess).
        case fine
        /// Under `warnBelowBytes`: warn, and say about how long is left.
        case low(secondsLeft: Int64)
        /// Under `refuseBelowBytes`: Record is dimmed and a tap records nothing.
        case full
    }

    public static func level(freeBytes: Int64?) -> Level {
        guard let freeBytes else { return .fine }
        if freeBytes < refuseBelowBytes { return .full }
        if freeBytes < warnBelowBytes { return .low(secondsLeft: max(0, freeBytes) / bytesPerSecond) }
        return .fine
    }

    /// True when a tap on Record must not start a recording.
    public static func refusesRecording(freeBytes: Int64?) -> Bool { level(freeBytes: freeBytes) == .full }

    /// "about 3 h left.": whole hours, rounded down, above an hour; below it, minutes rounded down to ten.
    public static func leftWords(secondsLeft: Int64) -> String {
        let minutes = max(0, secondsLeft) / 60
        if minutes >= 60 { return "about \(minutes / 60) h left." }
        if minutes < 10 { return "under 10 min left." }
        return "about \(minutes / 10 * 10) min left."
    }

    /// The warning in two parts, the first drawn bold: "Watch almost full:" and " about 3 h left.". Nil when there is
    /// nothing to warn about. A full Watch says it only when Record is tapped (`fullWords`).
    public static func warning(freeBytes: Int64?) -> (bold: String, rest: String)? {
        guard case let .low(secondsLeft) = level(freeBytes: freeBytes) else { return nil }
        return ("Watch almost full:", " " + leftWords(secondsLeft: secondsLeft))
    }

    /// What Record says when tapped on a full Watch, through the same failed line any start failure uses.
    public static let fullWords = "Watch full. Remove music or apps to record."
    /// A shape that differs from the warning's triangle, so "full" is not told apart by colour.
    public static let fullSymbol = "xmark.octagon"
    public static let warningSymbol = "exclamationmark.triangle"
}

/// What the status slot under Record, or the room kept under the player, shows (#6527 item 1, after #6552). One slot,
/// one line of priority, so a warning never pushes a control: the slot's room is always kept.
public enum WatchStatusSlot: Equatable, Sendable {
    /// Why a recording failed, or a notice (#6707).
    case problem
    /// Where the last Margin is going while that is news. Under the player this is drawn empty: the line above the
    /// buttons already says it.
    case news
    /// The low-storage warning.
    case storage
    /// The last filed sentence, once it is no longer news.
    case lastFiled
    case nothing

    /// The one call both slots make, under Record and under the player, so they can't rank a refusal differently: a
    /// refused last Margin (`.couldNotFile`) outranks the storage warning wherever it stands, as do news and the last
    /// filed sentence in their turn. A start failure or a notice is the recorder's state and is drawn before this.
    public static func pick(display: WatchMarginLedger.Display?, news: Bool, storageLow: Bool) -> WatchStatusSlot {
        if case .couldNotFile = display { return .problem }
        return pick(problem: false, news: news && display != nil, storageLow: storageLow, lastFiled: display != nil)
    }

    /// Whether a recorder notice leaves the room under Record to the last Margin's refusal (#6551). Only the cut-short
    /// note does: "What you said is kept" alone could read as saved. A discarded silent take, the complication's note
    /// and a start failure keep their place.
    public static func noticeGivesWay(_ notice: String, to display: WatchMarginLedger.Display?) -> Bool {
        guard notice == WatchRecordingCut.note, case .couldNotFile = display else { return false }
        return true
    }

    public static func pick(problem: Bool, news: Bool, storageLow: Bool, lastFiled: Bool) -> WatchStatusSlot {
        if problem { return .problem }
        if news { return .news }
        if storageLow { return .storage }
        if lastFiled { return .lastFiled }
        return .nothing
    }
}

/// The value the Watch's "Your place" screen sets (#6527 item 4): hours 0 to 99 and minutes 0 to 59, no seconds.
public struct WatchPlaceValue: Equatable, Sendable {
    public static let maxHours = 99

    public var hours: Int
    public var minutes: Int

    public init(hours: Int, minutes: Int) {
        self.hours = min(Self.maxHours, max(0, hours))
        self.minutes = min(59, max(0, minutes))
    }

    /// From a position in milliseconds, clamped to 0:00 to 99:59 and rounded down to the minute.
    public init(ms: Int) {
        let totalMinutes = max(0, ms) / 60_000
        self.init(hours: min(Self.maxHours, totalMinutes / 60), minutes: totalMinutes >= (Self.maxHours + 1) * 60 ? 59 : totalMinutes % 60)
    }

    /// Where the screen starts: the session's current estimate (its start position plus the time since it started),
    /// else 0 h 0 m.
    public static func starting(session: WatchSessionInfo?, now: Date) -> WatchPlaceValue {
        guard let session, let start = session.startPositionMs else { return WatchPlaceValue(hours: 0, minutes: 0) }
        let elapsed = WatchContract.milliseconds(seconds: max(0, now.timeIntervalSince(session.startedAt)))
        let (sum, overflow) = start.addingReportingOverflow(elapsed)
        return WatchPlaceValue(ms: overflow ? Int.max : sum)
    }

    public var ms: Int { (hours * 60 + minutes) * 60_000 }

    /// "1h 23m", the value trailing the row.
    public var short: String { "\(hours)h \(minutes)m" }

    /// "1 hour 23 minutes", for VoiceOver.
    public var spoken: String {
        "\(hours) hour\(hours == 1 ? "" : "s") \(minutes) minute\(minutes == 1 ? "" : "s")"
    }
}
