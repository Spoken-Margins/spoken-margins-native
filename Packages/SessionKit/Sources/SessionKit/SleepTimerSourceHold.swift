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
///
/// The hold survives only what the app does by itself: a voice or a summary reaching its end, a card's auto-play, the
/// return retrier. Anything the listener does ends it, except a pause (`ListenerAct.endsHold`). The app reports the
/// listener's acts at a few entry points, not at each control: every transport command (Lock Screen, headphones,
/// Watch, CarPlay, Live Activity), every resume of a paused voice or summary, and the listener's own Margin, card and
/// navigation actions. Two audits found a listener act that didn't end the hold (Next chapter with a summary; Play on a
/// paused voice), so the default is that a listener act ends it, and only a pause is named as keeping it.
public struct SleepTimerSourceHold: Equatable, Sendable {
    /// Something the listener did themselves. Every one ends the hold except a pause.
    public enum ListenerAct: Equatable, Sendable {
        /// A transport command from any surface: the app's buttons, the Lock Screen, headphones, the Watch, CarPlay,
        /// the Live Activity. `pausesPlayback` says which way a Play/Pause toggle went.
        case command(CompactControlCommand, pausesPlayback: Bool)
        /// A paused friend's Margin, Margin moment or review voice, own Margin, or Skim summary played on.
        case resumedVoice
        /// The listener started a Margin's voice, a Margin moment or a review, or a recording.
        case startedMargin
        /// Return to Source, Skip on a moment's voice, or Next Margin.
        case leftVoice
        /// The listener stopped a sounding voice by hiding its sender or the Margin, turning its reading off, or turning
        /// Margins off; the source it paused comes back, as it did before the timer.
        case stoppedVoice
        /// Dismissing a friend's Margin card that had paused the source.
        case dismissedCard
        /// A new sleep timer: the listener is awake.
        case armedTimer

        /// A pause stops sound and starts nothing, so it keeps the hold. Everything else is the listener taking over.
        public var endsHold: Bool {
            switch self {
            case .command(.pause, _): return false
            case .command(.togglePlayPause, let pausesPlayback): return !pausesPlayback
            case .command, .resumedVoice, .startedMargin, .leftVoice, .stoppedVoice, .dismissedCard, .armedTimer: return true
            }
        }
    }

    /// What happened, as the app reports it.
    public enum Event: Equatable, Sendable {
        /// The sleep timer ended while `sessionId` was the open session.
        case timerEnded(sessionId: String?)
        /// The source is playing again, by any route.
        case sourcePlayed
        /// The listener did something (`ListenerAct`).
        case listener(ListenerAct)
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
        case .sourcePlayed:
            heldSessionId = nil
        case .listener(let act):
            if act.endsHold { heldSessionId = nil }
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
