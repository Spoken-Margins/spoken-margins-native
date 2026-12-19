import Foundation

/// Starting the week before all of it is made (#6498).
///
/// ▶ on Your week used to wait while the whole week was rendered ("Getting it ready…"). Now the opening line and the
/// first Margin are rendered alone, and that short file plays at once while the rest is made. The rest is rendered
/// after the opening's own audio (the opening's sound goes in first, unchanged), so the longer file has the same sound
/// at the same times.
///
/// The opening ends in a one-second pause (twice the planner's gap) and then plain silence (`paddingMs`), so the player
/// never reaches an end, never pauses and keeps the app awake while the rest is made. It moves onto the whole week in
/// the middle of that pause; reached later, in the silence after it, it moves back to the pause's middle, so the
/// listener hears a longer pause, never a skip or a repeat of words.
public enum ListenBackOpening {
    /// The pause that ends the opening, where the player moves: wide enough that the player's seek tolerance
    /// (`seekToleranceMs` either side) keeps the landing in silence.
    public static let handoverGapMs = 1_000
    /// Silence after the opening's last pause, in its file only: what plays while the rest is late.
    public static let paddingMs = 120_000
    /// How far either side of where it is sent the player may land (`AVPlayer` seeks with ±0.25 s).
    public static let seekToleranceMs = 250

    /// The plan the week is made from in two goes, and where its rest begins in `parts`: the first part of the Margin
    /// after stop `throughStop` (0-based). The opening is the first Margin, or, for a paused week remade to pick up at
    /// Margin k, every Margin through k, so the place it starts at is in the file that plays first. The opening's last
    /// gap is widened to `handoverGapMs`. Nil when no Margin comes after it: the week is made whole, as before.
    public static func split(_ plan: ListenBackPlan, throughStop: Int = 0) -> (plan: ListenBackPlan, restStart: Int)? {
        let next = max(0, throughStop) + 1
        guard next < plan.stops.count else { return nil }
        let following = plan.stops[next].candidate.marginId
        guard let index = plan.parts.firstIndex(where: { $0.marginId == following }), index > 0 else { return nil }
        var widened = plan
        if case .gap = widened.parts[index - 1].segment {
            widened.parts[index - 1].segment = .gap(ms: handoverGapMs)
            return (widened, index)
        }
        widened.parts.insert(.init(marginId: widened.parts[index - 1].marginId, segment: .gap(ms: handoverGapMs)), at: index)
        return (widened, index + 1)
    }

    /// Where the player lands when it moves late: the middle of the opening's last pause.
    public static func landingMs(contentMs: Int) -> Int {
        max(0, contentMs - handoverGapMs / 2)
    }

    public enum Handover: Equatable, Sendable {
        /// Move onto the whole week now: at the live place (nil), or at this place, in silence.
        case now(atMs: Int?)
        /// Look again after this many milliseconds of real time: the pause is ahead.
        case wait(ms: Int)
    }

    /// When and where to move from the opening file to the whole week, given where the player is.
    ///
    /// - Parameters:
    ///   - playheadMs: where the player is now; nil when it hasn't said.
    ///   - isPlaying: false when it is paused or stopped: the move is silent then, so it happens at once.
    ///   - rate: the playback rate, to turn media time into real time.
    ///   - contentMs: where the opening's sound ends (after its last pause, before its padding).
    public static func handover(playheadMs: Int?, isPlaying: Bool, rate: Double, contentMs: Int) -> Handover {
        let landing = landingMs(contentMs: contentMs)
        guard let playheadMs else { return isPlaying ? .wait(ms: 200) : .now(atMs: nil) }
        // In the padding: nothing but silence was heard since the pause; play on from the pause's middle.
        if playheadMs >= contentMs { return .now(atMs: landing) }
        guard isPlaying else { return .now(atMs: nil) }
        let slack = handoverGapMs / 2 - seekToleranceMs
        if abs(playheadMs - landing) <= slack { return .now(atMs: nil) }
        // The rest of the pause is silence: back to its middle costs a moment's more silence, no words.
        if playheadMs > landing { return .now(atMs: landing) }
        let speed = rate > 0 ? rate : 1
        return .wait(ms: max(1, Int((Double(landing - playheadMs) / speed).rounded())))
    }
}
