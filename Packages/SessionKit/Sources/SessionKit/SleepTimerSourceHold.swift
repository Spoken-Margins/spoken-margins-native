/// Once the sleep timer has ended the listening, nothing brings the source back on its own until it plays again.
///
/// The timer pauses what is heard. When a voice is playing over a source it already paused (a friend's Margin, a
/// Margin moment or review, a Skim summary), there is nothing to pause, and that voice still owes the source back when
/// it ends, so the item used to play on with no timer left (audit 2026-12-18). Only the listener's own tapped Margin
/// had its promise dropped (#1538). This is the one rule every such return asks, rather than each voice's promise
/// being cancelled at expiry.
///
/// It holds no "should the source resume" promise of its own: each voice keeps its own (`SharedMarginReturnClaim`, the
/// moment conductor, the Skim bridge), and this only says whether a return the listener did not ask for may run now.
/// The hold belongs to the session the timer ended, and ends the moment that source plays again, which after expiry
/// can only be the listener's doing (Play, the Lock Screen, headphones, a new item).
public struct SleepTimerSourceHold: Equatable, Sendable {
    private var heldSessionId: String?

    public init() {}

    /// The sleep timer ended while `sessionId` was the open session.
    public mutating func timerEnded(sessionId: String?) {
        heldSessionId = sessionId
    }

    /// The source is playing: the listener has taken it back.
    public mutating func sourcePlayed() {
        heldSessionId = nil
    }

    /// Whether a voice ending, or a Skim summary finishing, may start `sessionId`'s source again by itself.
    public func allowsReturnOnItsOwn(sessionId: String?) -> Bool {
        guard let heldSessionId else { return true }
        return heldSessionId != sessionId
    }
}
