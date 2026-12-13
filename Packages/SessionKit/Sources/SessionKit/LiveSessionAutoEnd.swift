import Foundation

/// A live session nobody ended stops by itself (#5628; live-sessions DESIGN section 2: "A forgotten session ends itself
/// 8 hours after it started, at its last Margin, and says so").
///
/// The rule runs where every read of the session store runs (`LiveSessionFileWorker.sessions(now:)`), so whatever reads
/// the sessions next (a launch, coming back to the foreground, Siri, a Watch Margin, a new Start) finds it already
/// ended. Nothing waits on a timer. The session lands in the ordinary ended state, with `endReason` "auto", so the finish
/// card, Line Up, Save, Move and Discard all apply as after a tapped End; it offers no Resume
/// (`LiveSessionWatchSessions.resumableUntil`).
///
/// The 8 hours run from the Start tap (`startedAt`), the clock the Watch already uses (`WatchContract.autoEndAfter`), so
/// both devices agree. The end is the last Margin taken inside those 8 hours, or the start when there is none. A Margin
/// that arrives later but was taken inside them (a Watch Margin delivered late) belongs to the session and moves its end
/// (`settle`); one taken after them is noted "after the session ended".
///
/// No database or packet change: `endReason` is an existing optional string, and an earlier build reads an "auto"
/// session as ended.
public enum LiveSessionAutoEnd {
    /// `LiveSession.endReason` for a session that ended itself.
    public static let reason = LiveSessionWatchSessions.EndReason.auto.rawValue

    /// The words every screen uses for it.
    public static let words = "Ended automatically"

    /// When a session started at `startedAt` ends itself.
    public static func deadline(for session: LiveSession) -> Date {
        session.startedAt.addingTimeInterval(WatchContract.autoEndAfter)
    }

    /// True for a session that ended itself.
    public static func endedAutomatically(_ session: LiveSession) -> Bool {
        session.endReason == reason && session.endedAt != nil
    }

    /// `session`, ended by the rule, or nil when the rule doesn't touch it: it has already ended (by a tap, the Watch, a
    /// later start, or itself), is saved, is a quick session (they have their own 30-minute rule), or is still inside
    /// its 8 hours. A clock set back before the start ends nothing.
    public static func apply(_ session: LiveSession, now: Date) -> LiveSession? {
        guard session.endedAt == nil, session.isQuick != true, session.savedItemId == nil,
              now >= deadline(for: session) else { return nil }
        var ended = session
        ended.endReason = reason
        ended.endTappedAt = nil
        ended.endNote = nil
        ended.endedAt = ended.startedAt
        settle(&ended)
        return ended
    }

    /// Puts an automatically ended session's end at its last Margin taken within its 8 hours (the start when there is
    /// none), and notes "after the session ended" only on Margins taken after that. Runs on every write of such a
    /// session, so a Margin filed into it late, from any path, leaves the end right. Leaves every other session, and a
    /// saved one, alone.
    public static func settle(_ session: inout LiveSession) {
        guard endedAutomatically(session), session.savedItemId == nil else { return }
        let deadline = deadline(for: session)
        let inside = session.margins.filter { $0.markedAt >= session.startedAt && $0.markedAt <= deadline }
        let end = inside.map(\.markedAt).max() ?? session.startedAt
        session.endedAt = end
        for index in session.margins.indices {
            let markedAt = session.margins[index].markedAt
            if markedAt > end {
                session.margins[index].filingNote = session.margins[index].filingNote ?? LiveSessionFiling.afterEndNote
            } else if session.margins[index].filingNote == LiveSessionFiling.afterEndNote {
                session.margins[index].filingNote = nil
            }
        }
    }
}

/// What the finish card of a session that ended itself shows (#5628 Design, screen 2): its last Margin, marked "Ended
/// here · 11:48 AM", so the end is shown rather than described.
public enum LiveSessionAutoEndWords {
    /// The Margin the session ended at: the last one taken at or before its end.
    public static func lastMargin(of session: LiveSession) -> LiveSessionMargin? {
        guard let end = session.endedAt else { return nil }
        return session.margins.filter { $0.markedAt <= end }.max { $0.markedAt < $1.markedAt }
    }

    /// "Ended here · 11:48 AM", with the date added when it isn't today: "Ended here · Dec 7, 11:48 AM".
    public static func endedHere(
        _ margin: LiveSessionMargin, now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if !calendar.isDate(margin.markedAt, inSameDayAs: now) {
            style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        }
        return "Ended here · \(margin.markedAt.formatted(style))"
    }
}

/// A Debug-only way to move the live-session clock forward, so the Test Desk can prove the 8-hour rule on a simulator
/// without waiting 8 hours or writing into the app's container (#5628). Launch the app with the environment variable
/// `SPOKEN_MARGINS_LIVE_SESSION_CLOCK_OFFSET_HOURS=9` (through `simctl launch`, set it as
/// `SIMCTL_CHILD_SPOKEN_MARGINS_LIVE_SESSION_CLOCK_OFFSET_HOURS=9`) or the argument
/// `--live-session-clock-offset-hours=9`: the session store then reads "now" as 9 hours later. It moves only the time
/// the 8-hour rule reads, nothing else in the app. A Release build compiles the override out and always reads the real
/// clock.
public enum LiveSessionClockOverride {
    public static let environmentKey = "SPOKEN_MARGINS_LIVE_SESSION_CLOCK_OFFSET_HOURS"
    public static let argumentPrefix = "--live-session-clock-offset-hours="
    /// The largest offset taken, so a typo can't move the clock years ahead.
    public static let maxHours: Double = 24 * 14

    /// The offset in seconds the launch asks for, or nil when it asks for none or something unreadable. Pure, so it is
    /// host-tested; the argument wins over the environment.
    public static func offset(environment: [String: String], arguments: [String]) -> TimeInterval? {
        let fromArgument = arguments.last { $0.hasPrefix(argumentPrefix) }.map { String($0.dropFirst(argumentPrefix.count)) }
        guard let raw = (fromArgument ?? environment[environmentKey])?.trimmingCharacters(in: .whitespaces),
              let hours = Double(raw), hours.isFinite, hours > 0, hours <= maxHours else { return nil }
        return hours * 60 * 60
    }

    /// The clock the app's session store reads: the real one, moved forward in a Debug build launched with an offset.
    public static func appClock(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> @Sendable () -> Date {
        #if DEBUG
        if let offset = offset(environment: environment, arguments: arguments) {
            return { Date().addingTimeInterval(offset) }
        }
        #endif
        return { Date() }
    }
}
