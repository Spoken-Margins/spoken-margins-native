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
