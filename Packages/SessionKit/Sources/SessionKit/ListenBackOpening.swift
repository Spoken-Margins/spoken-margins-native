import Foundation

/// Starting the week before all of it is made (#6498).
///
/// ▶ on Your week used to wait while the whole week was rendered ("Getting it ready…"). Now the opening line and the
/// first Margin are rendered alone, and that short file plays at once while the rest is made. The rest is rendered
/// after the opening's own audio (the opening file goes in first, unchanged), so the longer file has the same sound at
/// the same times; the player moves onto it in the middle of the one-second pause that ends the opening, where a move
/// can't be heard.
///
/// The week never pauses while the rest is made (Design update on #6498, 2026-12-19). The opening's file goes on after
/// that pause with up to two minutes of silence (`trailingSilenceMs`), which the whole week leaves out: when the rest is
/// late, the listener hears a longer pause and the week plays on from the pause's middle, never a repeat or a skip.
public enum ListenBackOpening {
    /// Where the rest of the week begins in `plan.parts`: the first part of the Margin after stop `throughStop` (0-based).
    /// The opening is the first Margin, or, for a paused week remade to pick up at Margin k, every Margin through k, so
    /// the place it starts at is in the file that plays first. Nil when no Margin comes after it: the week is made whole.
    public static func splitIndex(of plan: ListenBackPlan, throughStop: Int = 0) -> Int? {
        let next = max(0, throughStop) + 1
        guard next < plan.stops.count else { return nil }
        let second = plan.stops[next].candidate.marginId
        guard let index = plan.parts.firstIndex(where: { $0.marginId == second }), index > 0 else { return nil }
        return index
    }

    /// The pause that ends the opening: twice the planner's half second, so its middle is a safe place to move at.
    public static let endingPauseMs = 1_000
    /// The silence after that pause in the opening's own file, so the player keeps playing while a late rest is made.
    public static let trailingSilenceMs = 120_000

    /// The player is sent to the middle of a silence (`landingMs`): it may land up to `seekToleranceMs` either side of
    /// where it is sent, so the landing stays inside the planner's 500 ms gap. A playing player moves only while it is
    /// within `aimSlackMs` of that point, so the old file is still in the same silence when the new one takes over;
    /// past the middle of the opening's last pause it moves at once, since only silence follows it.
    public static let aimSlackMs = 100
    /// The player's seek tolerance either side of a place it is sent to (`AVPlayer.seek(to:toleranceBefore:toleranceAfter:)`).
    public static let seekToleranceMs = 250

    /// Where a move sends the player: the middle of the silence it is in (or, past the opening's last silence at its
    /// end, of that one), never the live place there, which may be up to `aimSlackMs` off the middle and, with the
    /// seek tolerance, land in a word (audit on db41e25). Nil out of every silence: a paused player the listener left
    /// mid-Margin resumes from where it is, as any resume does.
    public static func landingMs(playheadMs: Int?, quietRangesMs: [Range<Int>]) -> Int? {
        guard let playheadMs else { return nil }
        let sorted = quietRangesMs.sorted { $0.lowerBound < $1.lowerBound }
        if let range = sorted.first(where: { $0.lowerBound <= playheadMs && playheadMs <= $0.upperBound }) {
            return aimPoint(in: range)
        }
        if let last = sorted.last, playheadMs > last.upperBound { return aimPoint(in: last) }
        return nil
    }

    /// The place to keep for a week left while its opening plays (#6498). In the opening's trailing silence, which the
    /// whole week leaves out, the live place is up to two minutes past where the whole week goes on, so keeping it would
    /// skip the start of the next Margin: it keeps the ending pause's middle instead (`landingMs`), or the opening's end
    /// when its silences aren't known. Before the silence, the live place is the same in both files and is kept.
    public static func keptPlaceMs(playheadMs: Int, openingEndMs: Int?, quietRangesMs: [Range<Int>]) -> Int {
        guard let openingEndMs, playheadMs >= openingEndMs else { return playheadMs }
        return min(landingMs(playheadMs: playheadMs, quietRangesMs: quietRangesMs) ?? openingEndMs, openingEndMs)
    }

    /// The latest place a week may resume at after it was left in its opening's trailing silence (#6498, audits on
    /// 68531f0, a513a72 and 2ead975). That silence is in the opening's file only, so a place saved there is past where
    /// the whole week goes on, and every way back into the week would start partway into the next Margin: ▶ on the
    /// card, the Library, Continue listening, Now Playing, a relaunch, or a move onto the whole week that failed. Kept on
    /// the week's record (`ListenBackHistory.Episode.resumeCap`) until the whole week plays on, and read by every resume
    /// through `seekMs(resumingAtMs:)`.
    public struct ResumeCap: Codable, Equatable, Sendable {
        /// The session that played the opening, whose saved place may be in the silence; nil when it wasn't known.
        public var sessionId: String?
        /// The ending pause's middle (`keptPlaceMs`).
        public var ms: Int

        public init(sessionId: String?, ms: Int) {
            self.sessionId = sessionId
            self.ms = ms
        }

        /// How far past the cap a resume may start before it is moved back: the player's place reads late by up to a
        /// tick, and the ending pause runs 500 ms past its middle.
        public static let slackMs = 1_000

        /// Where a resume of the whole week at `placeMs` must go instead: the cap when the place is past it (in the
        /// silence's span), nil when it may stay.
        public func seekMs(resumingAtMs placeMs: Int?) -> Int? {
            guard let placeMs, placeMs > ms + Self.slackMs else { return nil }
            return ms
        }
    }

    /// The cap for a week whose opening is in the player at `playheadMs`: set once the playhead is in the opening's
    /// trailing silence, nil before it (the place is the same in both files there).
    public static func resumeCap(playheadMs: Int, sessionId: String?, openingEndMs: Int?, quietRangesMs: [Range<Int>]) -> ResumeCap? {
        guard let openingEndMs, playheadMs >= openingEndMs else { return nil }
        return ResumeCap(sessionId: sessionId,
                         ms: keptPlaceMs(playheadMs: playheadMs, openingEndMs: openingEndMs, quietRangesMs: quietRangesMs))
    }

    public enum Handover: Equatable, Sendable {
        /// Move onto the whole week now.
        case now
        /// Look again after this many milliseconds of real time: the next safe point is ahead.
        case wait(ms: Int)
        /// No silence to move in (an opening with no gaps): the opening plays out, and the rest plays on from its end
        /// once it is made.
        case noneLeft
    }

    /// When to move from the opening file to the whole week, given where the player is.
    ///
    /// - Parameters:
    ///   - playheadMs: where the player is now; nil when it hasn't said.
    ///   - isPlaying: false when it is paused or stopped: the move is silent then, so it happens at once.
    ///   - rate: the playback rate, to turn media time into real time.
    ///   - quietRangesMs: the silences in the opening file (the planner's gaps, the last one its ending pause), in media
    ///     time. Only silence follows the last one (`trailingSilenceMs`).
    public static func handover(playheadMs: Int?, isPlaying: Bool, rate: Double, quietRangesMs: [Range<Int>]) -> Handover {
        guard isPlaying else { return .now }
        guard let playheadMs else { return .wait(ms: 200) }
        let speed = rate > 0 ? rate : 1
        let sorted = quietRangesMs.sorted(by: { $0.lowerBound < $1.lowerBound })
        for (index, range) in sorted.enumerated() {
            let aim = aimPoint(in: range)
            if abs(playheadMs - aim) <= slack(in: range) { return .now }
            // In the second half of the ending pause, or the silence after it: the move lands at the pause's middle.
            if index == sorted.count - 1, playheadMs > aim { return .now }
            if playheadMs < aim {
                return .wait(ms: max(1, Int((Double(aim - playheadMs) / speed).rounded())))
            }
        }
        return .noneLeft
    }

    static func aimPoint(in range: Range<Int>) -> Int {
        range.lowerBound + range.count / 2
    }

    static func slack(in range: Range<Int>) -> Int {
        min(aimSlackMs, range.count / 2)
    }
}
