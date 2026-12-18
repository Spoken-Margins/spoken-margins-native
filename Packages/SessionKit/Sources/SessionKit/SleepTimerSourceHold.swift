/// Once the sleep timer has ended the listening, nothing that was already under way brings the source back on its own.
///
/// The timer pauses what is heard. When a voice is playing over a source it already paused (a friend's Margin, a
/// Margin moment or review, a Skim summary), there is nothing to pause, and that voice still owes the source back when
/// it ends, so the item used to play on with no timer left (#6391). Only the listener's own tapped Margin had its
/// promise dropped (#1538). This is the one rule every such return asks, rather than each voice's promise being
/// cancelled at expiry.
///
/// It holds no "should the source resume" promise of its own: each voice keeps its own (`SharedMarginReturnClaim`, the
/// moment conductor, the Skim bridge), and this only says whether a return the listener did not ask for may run now.
/// The hold is against playback that was under way when the timer ended. Anything the listener starts afterwards
/// ends it (the table in `note(_:)`), so a Margin, moment or review they start the next morning returns as usual.
public struct SleepTimerSourceHold: Equatable, Sendable {
    /// What happened, as the app reports it.
    public enum Event: Equatable, Sendable {
        /// The sleep timer ended while `sessionId` was the open session.
        case timerEnded(sessionId: String?)
        /// The source is playing again (Play, the Lock Screen, headphones, a lead-in the listener started).
        case sourcePlayed
        /// The listener started a Margin's voice, a Margin moment or a review, or a recording, themselves.
        case listenerStartedMargin
        /// The listener pressed Next chapter or Skim (in the app, the Live Activity, the Lock Screen). A summary it
        /// starts, or one it skips, plays on at its landing place, as a plain chapter jump does, though the source
        /// doesn't play until the summary ends.
        case listenerNavigated
        /// The listener's Play (in the app, the Lock Screen, headphones) unpaused a voice or a Skim summary that was
        /// paused when the timer ran out. The source stays paused until it ends, so `.sourcePlayed` can't end the hold
        /// for it; when it ends the source plays on, as before the timer (audit of #6394 on a3f6137).
        case listenerResumed
        /// The listener armed a new sleep timer.
        case timerArmed
        /// The open session is now `sessionId` (another item, a new session, or none).
        case sessionChanged(to: String?)
        /// The app started a voice on its own: a card's auto-play, a review's next Margin. Playback that was under way
        /// carries on, so the hold stays.
        case automaticVoiceStarted
    }

    private var heldSessionId: String?

    public init() {}

    public var isHolding: Bool { heldSessionId != nil }

    public mutating func note(_ event: Event) {
        switch event {
        case .timerEnded(let sessionId):
            heldSessionId = sessionId
        case .sourcePlayed, .listenerStartedMargin, .listenerNavigated, .listenerResumed, .timerArmed:
            heldSessionId = nil
        case .sessionChanged(let sessionId):
            if sessionId != heldSessionId { heldSessionId = nil }
        case .automaticVoiceStarted:
            break
        }
    }

    /// Whether a voice ending, or a Skim summary finishing, may start `sessionId`'s source again by itself.
    public func allowsReturnOnItsOwn(sessionId: String?) -> Bool {
        guard let heldSessionId else { return true }
        return heldSessionId != sessionId
    }
}
