import Foundation

/// Changing a live session's details while it runs (#2832): starting is one tap with blanks allowed, so the kind, the
/// name, the source clock and the chapter or page are all settable afterwards.
///
/// Every field is one the session already stores, so a session saved by this build reads in an earlier one unchanged.
/// Moving the source clock moves it for the whole session, existing Margins included: the original start position
/// was the listener's estimate, and a correction to it applies to every Margin that estimate placed. A Margin whose
/// position the listener slid by hand (`listenerPositionMs`) keeps that position.
public enum LiveSessionEdit {
    /// Sets the kind. A paper book has no clock, but the clock the session had is kept, only hidden, so a slip of the
    /// finger on the kind control loses nothing. Changing to a meeting from a kind with no clock leaves the start
    /// unknown, as starting a meeting without a clock typed does (#3241): 0:00 would be a guess nothing says is one.
    public static func setKind(_ kind: ElsewhereKind, on session: inout LiveSession) {
        guard session.kind != kind else { return }
        session.kind = kind
    }

    public static func setTitle(_ title: String, on session: inout LiveSession) {
        session.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the session is about (#3491). Trimmed; blank clears it. Unchanged words rewrite nothing.
    public static func setDescription(_ text: String, on session: inout LiveSession) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = trimmed.isEmpty ? nil : trimmed
        guard new != session.sessionDescription else { return }
        session.sessionDescription = new
    }

    public enum StatedStartError: Error, Equatable, LocalizedError {
        case inFuture
        case afterEnd

        public var errorDescription: String? {
            switch self {
            case .inFuture: "The start can't be in the future."
            case .afterEnd: "The start can't be after the end."
            }
        }
    }

    /// The start time the listener says the session had (#3491), for display and export. Never touches `startedAt`,
    /// which drives the clock and every Margin's offset. Throws, changing nothing, for a time after `now` or after
    /// the end. Nil clears it.
    public static func setStatedStart(_ date: Date?, now: Date, on session: inout LiveSession) throws {
        if let date {
            if date > now { throw StatedStartError.inFuture }
            if let end = session.endedAt, date > end { throw StatedStartError.afterEnd }
        }
        guard session.statedStartedAt != date else { return }
        session.statedStartedAt = date
    }

    /// The chapter, page or percent the session started at. Blank clears it. What can be read as a place ("p. 118",
    /// "chapter seven", "40%") is kept as one, in the unit the listener used, and its words normalised ("Page 118");
    /// anything else stays as typed.
    public static func setStartWhere(_ text: String, on session: inout LiveSession) {
        // Unchanged words are left as they were, so opening the details of a session from an earlier build rewrites nothing.
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == (session.startWhere ?? "") { return }
        let read = LiveSessionWhere.interpret(clockText: "", whereText: text, kind: session.kind)
        session.startWhere = read.text
        session.startPlace = read.place
    }

    /// Takes the start a meeting's end clock implies as the start position (see `LiveSessionPlaceMap.clockCheck`).
    /// False, changing nothing, when there is nothing to take or it would put the start after the end.
    @discardableResult
    public static func useImpliedStart(on session: inout LiveSession) -> Bool {
        // A negative start (Start tapped before the call's clock began) is not offered: it is said, not adopted.
        guard let check = LiveSessionPlaceMap.clockCheck(for: session), check.impliedStartMs >= 0,
              (try? LiveSessionPositionMap.validate(startPositionMs: check.impliedStartMs, endPositionMs: session.endPositionMs)) != nil
        else { return false }
        session.startPositionMs = check.impliedStartMs
        return true
    }

    /// Says where the source is at `now`: "the meeting is at 12:30". The clock then runs from there, so the start
    /// position becomes 12:30 minus the time since Start. That can be negative: Start tapped in the lobby, before the
    /// meeting's own clock began. Margins taken before then read as 0:00. Throws, changing nothing, when the start
    /// would be after the end position.
    public static func setSourceClock(positionMs: Int, at now: Date, on session: inout LiveSession) throws {
        let sinceStartMs = max(0, Int((now.timeIntervalSince(session.startedAt) * 1_000).rounded()))
        let start = positionMs - sinceStartMs
        try LiveSessionPositionMap.validate(startPositionMs: start, endPositionMs: session.endPositionMs)
        session.startPositionMs = start
        session.sourceClockSetAt = now // the Watch's Set and the screen's both stamp it, so the newer one wins (#6527)
    }
}
