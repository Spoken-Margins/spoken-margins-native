import Foundation

/// The buttons on the pinned Margin card (#3597): one button per job, none that has nowhere to go, in the flattest rows
/// that keep every title whole (#5707). Titles and VoiceOver hints come from the stage and the press the Next Margin
/// button would make, so a button never says something its tap does not do. The view maps each `Job` to the model call it already had.
extension PinnedMarginCard {
    public struct Action: Equatable, Sendable {
        /// What the tap does. The app carries it out.
        public enum Job: Hashable, Sendable {
            /// The Next Margin press (`NextMarginPress`): to the next Margin's lead-in, or straight to the Margin.
            case goToNextMargin
            /// Stops the Margin that is sounding or failed; the source carries on.
            case skipThisMargin
            case retry
            /// "Play this moment" or a review, at its lead-in: play the Margin now.
            case playMomentNow
            /// Ends a plain moment's lead-in; the source keeps its play state (`MarginMomentConductor.cancel`).
            case keepListening
            /// Stops a review (from its lead-in, or while a can't-play listening's voice plays): the source PAUSES. If no Margin of the review has played yet it goes back
            /// to where the listener was; after that it stays where it is, unless the listener's own place was ahead
            /// (`MarginMomentSequence.placeToReturnToWhenStopped`).
            case stopReview
            /// Stops a plain moment that is listening for the listener's other Margins.
            case stopPlayingMine
            case listen
            case dismiss
            /// Hides the card for a Margin the listener went to that is never spoken; the source keeps playing (#4934).
            case dismissSilentMargin
            /// Next Stop on a research collection's stop card (#5872): to the next AI stop, into the next source after a
            /// source's last stop. Only a tap moves on; doing nothing keeps the source playing.
            case nextStop
            /// "Start a minute earlier" (#4171): plays this Margin again after one more minute of the source
            /// (`StartEarlier`). Shown in a friend's run-up and while a friend's voice plays, never at AX3 and above.
            case startEarlier
            /// "Let Cole know" on the caught-up card (#4785): opens the share sheet with `CatchUpRun.shareText`. The card stays.
            case letFriendKnow
            /// Puts the caught-up card away.
            case dismissCaughtUp
            /// "Change" on the kept card (#5554): reopens "Where should your Margins go?" in its Settings form over Now
            /// Playing. The view draws it on the headline row, never in the button row.
            case changeMarginDestination
            /// One of an assistant's choices on its decision's card (#6345): saves a written answer of those words.
            case answer(String)
            /// Deletes the answer just saved from a decision's card (`Decision.undoMarginId`), within its 5 s.
            case undoAnswer

            /// Held while a Margin is being recorded (`recordingNavigationIsLocked`): drawn dimmed, not hidden.
            public var followsNavigationLock: Bool { self == .goToNextMargin || self == .startEarlier }
        }

        public enum Prominence: Equatable, Sendable { case primary, secondary, quiet }

        public let job: Job
        public let title: String
        /// What the tap does, for VoiceOver.
        public let hint: String
        public let prominence: Prominence
    }

    /// The buttons the card draws at a text size: `actions`, without "Start a minute earlier" at accessibility3 and above,
    /// so the stacked card stays inside its height budget (#4171 Design; `PinnedMarginCardLayoutTests`). The view and its
    /// layout test both read this, so they can't disagree about which buttons are on the card.
    public func shownActions(atAccessibility3OrLarger large: Bool) -> [Action] {
        // Change is drawn beside the headline (or under the detail at accessibility sizes), not in the button row (#5554).
        let row = actions.filter { $0.job != .changeMarginDestination }
        return large ? row.filter { $0.job != .startEarlier } : row
    }

    /// The kept card's "Change" (#5554 Design, Screen 4): drawn trailing on the headline row, or under the detail at the
    /// accessibility sizes. Nil on every other card.
    public var headlineAction: Action? {
        actions.first { $0.job == .changeMarginDestination }
    }

    /// The ways the card may lay out `shownActions` in rows, flattest first (#5707). The view draws the first one in which
    /// every button's whole title fits on one line, and the last one from `.xLarge` up, so no button is ever cut:
    /// 1. one row, every button;
    /// 2. the first non-quiet button with every quiet button, then each other button on a row of its own;
    /// 3. each non-quiet button on a row of its own, then the quiet buttons on the last row.
    /// A card with no non-quiet button has only the first. Repeats are dropped (a main button and its quiet exit make
    /// the first two the same). Empty when the card draws no buttons.
    public func buttonArrangements(atAccessibility3OrLarger large: Bool) -> [[[Action]]] {
        let shown = shownActions(atAccessibility3OrLarger: large)
        guard !shown.isEmpty else { return [] }
        let loud = shown.filter { $0.prominence != .quiet }
        let quiet = shown.filter { $0.prominence == .quiet }
        var candidates = [[shown]]
        if let first = loud.first {
            candidates.append([[first] + quiet] + loud.dropFirst().map { [$0] })
            candidates.append(loud.map { [$0] } + (quiet.isEmpty ? [] : [quiet]))
        }
        return candidates.reduce(into: []) { kept, rows in
            if !kept.contains(rows) { kept.append(rows) }
        }
    }

    /// The rows where the card's type stops growing (on its side from xLarge, upright on an iPhone at the accessibility
    /// sizes): the first main button and every quiet one share a row, so Dismiss sits beside Listen, and each other main
    /// button has a row of its own (#6771, #6798). Nil where nothing would share, and on an assistant's question, whose
    /// choices stay equal rows.
    public func sharedRowArrangement(atAccessibility3OrLarger large: Bool) -> [[Action]]? {
        guard decision == nil else { return nil }
        let shown = shownActions(atAccessibility3OrLarger: large)
        let quiet = shown.filter { $0.prominence == .quiet }
        let loud = shown.filter { $0.prominence != .quiet }
        guard let first = loud.first, !quiet.isEmpty else { return nil }
        return [[first] + quiet] + loud.dropFirst().map { [$0] }
    }

    /// Whether the card has anything to tap: one with no buttons never draws past its room (#7112).
    public var hasButtons: Bool { !actions.isEmpty }

    /// The card that says a friend's Margins are over. It has no buttons, so the follow offer may take its place (#7112).
    public var isLastMargin: Bool {
        if case .lastMargin = stage { return true }
        return false
    }

    /// Whether the card may float over the page where the item keeps no room for it: a friend's card with no button would
    /// stay there with no way to put it away (#7112). The listener's own cards leave by themselves.
    public var mayFloat: Bool { hasButtons || subject == .yours }

    /// "Start a minute earlier", where the card offers it: a friend's Margin (never the listener's own), a listening with a
    /// run-up to lengthen (never a can't-play one, which has none), and a plan the model found.
    private var startEarlier: Action? {
        guard canStartEarlier, case .friend = subject, !chainsWithoutLeadIn else { return nil }
        return Action(
            job: .startEarlier, title: "Start a minute earlier",
            hint: "Plays one more minute of the \(noun.inSentence) before this Margin.", prominence: .secondary)
    }

    /// A decision's card (#6345): its choices, the default first and primary, then the card's one way out. Nil for every
    /// other card, and for a decision once a choice is tapped (then only the way out stays).
    private func decisionActions(ahead: String) -> [Action]? {
        guard let decision, subject.isStop else { return nil }
        let exit: Action
        switch stage {
        case .waitingForTap:
            exit = Action(job: .dismiss, title: "Dismiss", hint: "Leaves this question unanswered.", prominence: .quiet)
        case .silentHere:
            exit = Action(job: .dismissSilentMargin, title: "Dismiss", hint: "Hides this card. The \(ahead) keeps playing.", prominence: .quiet)
        case .speaking, .reading, .voicePaused, .loading:
            exit = Action(job: .skipThisMargin, title: "Skip", hint: "Stops reading the question and carries on with the \(ahead).", prominence: .quiet)
        default:
            return nil
        }
        guard decision.answeredWith == nil else {
            guard decision.undoMarginId != nil else { return [exit] }
            return [Action(job: .undoAnswer, title: "Undo", hint: "Deletes this answer.", prominence: .secondary), exit]
        }
        let ordered = decision.options.filter { $0 == decision.defaultOption } + decision.options.filter { $0 != decision.defaultOption }
        let choices = ordered.map { option in
            Action(
                job: .answer(option), title: option,
                hint: option == decision.defaultOption ? "The default. Answers with these words." : "Answers with these words.",
                prominence: option == decision.defaultOption ? .primary : .secondary)
        }
        return choices + [exit]
    }

    /// The card's buttons, left to right. Empty when nothing on the card has anywhere to go.
    public var actions: [Action] {
        let ahead = noun.inSentence
        if let decisionActions = decisionActions(ahead: ahead) { return decisionActions }
        let skip = Action(job: .skipThisMargin, title: "Skip this Margin", hint: "Stops this Margin and carries on with the \(ahead).", prominence: .secondary)
        let stop = Action(
            job: .stopReview, title: "Stop Margins",
            hint: "Stops these Margins and pauses the \(ahead). If none of them has played yet, it goes back to where you were.",
            prominence: .quiet)
        switch stage {
        case .speaking, .reading, .voicePaused, .loading:
            // The one button while a voice sounds skips it: the episode plays on from where the Margin ended. It never says
            // "Next Margin", because stopping a voice does not move the listener to the next one; the next Margin's own
            // lead-in button ("Skip to just before Cole", for a friend's) comes once the voice is over (audit on #3623).
            // Never a Stop beside it: three exits for one short voice (#3597 proposal: "No Stop button; the pause control
            // already does that job"). The one exception is a can't-play listening: its Margins chain with no lead-in, so
            // the lead-in's Stop never comes and pause leaves the review armed. Stop stays there as the way out.
            if run == .review && chainsWithoutLeadIn { return [skip, stop] }
            // While a friend's voice plays, the listener may want more of the episode first (#4171): a second job, not a
            // second exit. Only while it speaks: a paused or loading voice keeps its one button.
            if stage == .speaking, let startEarlier { return [skip, startEarlier] }
            return [skip]
        case .failed:
            let retry = Action(job: .retry, title: "Retry", hint: "Tries to play this Margin again.", prominence: .secondary)
            return [retry, skip]
        case .comingUp:
            return comingUpActions(ahead: ahead, stop: stop)
        case .waitingForTap:
            let listen = Action(job: .listen, title: "Listen", hint: "Plays this Margin.", prominence: .primary)
            let dismiss = Action(job: .dismiss, title: "Dismiss", hint: "Leaves this Margin unplayed.", prominence: .quiet)
            // A stop crossed on a collection's stop trail also offers the next stop (#5872); none on the last stop.
            guard let next = stopTrailNext else { return [listen, dismiss] }
            return [listen, Action(job: .nextStop, title: next, hint: "Goes to the next stop. Nothing skips unless you tap.", prominence: .secondary), dismiss]
        case .upNext(_, let arrival):
            if case .yours = subject {
                return [Action(job: .stopPlayingMine, title: "Stop playing my Margins", hint: "Your other Margins stop playing by themselves.", prominence: .secondary)]
            }
            return upNextAction(arrival: arrival, ahead: ahead).map { [$0] } ?? []
        case .silentHere:
            // No Next Margin: the Skim arrows sit right under the card.
            let dismiss = Action(job: .dismissSilentMargin, title: "Dismiss", hint: "Hides this card. The \(ahead) keeps playing.", prominence: .quiet)
            // On a collection's stop trail the card offers the next stop (#5872); none on the last stop.
            guard let next = stopTrailNext else { return [dismiss] }
            return [Action(job: .nextStop, title: next, hint: "Goes to the next stop. Nothing skips unless you tap.", prominence: .primary), dismiss]
        case .savedHere(_, .keptInApp):
            return [Action(
                job: .changeMarginDestination, title: "Change",
                hint: "Opens Where should your Margins go.", prominence: .quiet)]
        case .answerSaved, .savedHere, .lastMargin:
            return []
        case .caughtUp(let stillNew, _, _, _):
            let dismiss = Action(job: .dismissCaughtUp, title: "Dismiss", hint: "Hides this card.", prominence: .quiet)
            // With something still new the card only says so: no thanks to send for what wasn't heard.
            guard stillNew == 0 else { return [dismiss] }
            let tell = Action(
                job: .letFriendKnow, title: "Let \(subject.buttonName ?? "them") know",
                hint: "Opens the share sheet with a short message.", prominence: .secondary)
            return [tell, dismiss]
        }
    }

    /// The two presses between a friend's Margins read as one action, "Skip to …", the words the owner said yes to on
    /// 2026-11-05 (#3791): the first goes to just before the Margin, the second to the Margin. Your own Margins keep
    /// "Jump to 20 sec before it" and "Play it now"; his answer was for a friend's.
    ///
    /// The name in a button is its short form (`Subject.buttonName`): at the largest text size a button wraps and stacks
    /// under its words, and a full long name made the card taller than half the screen (#4001, the reason #3979 was
    /// reverted). The headline and the other lines keep the full name.
    private var playNowTitle: String {
        guard case .friend = subject else { return "Play it now" }
        return "Skip to \(subject.buttonName ?? "it") now"
    }

    /// How far before the Margin the hop goes: the sender's choice for this Margin (#4171), else the review's 20 sec.
    private var leadInSeconds: Int {
        (targetLeadInMs ?? MarginMomentSequence.reviewLeadInMs) / 1_000
    }

    /// "20 seconds", "1 minute", "90 seconds": a whole number of minutes reads as minutes.
    static func span(seconds: Int) -> String {
        if seconds >= 60, seconds % 60 == 0 {
            let minutes = seconds / 60
            return "\(minutes) minute\(minutes == 1 ? "" : "s")"
        }
        return "\(seconds) second\(seconds == 1 ? "" : "s")"
    }

    private func hopTitle(seconds: Int) -> String {
        guard case .friend = subject else { return "Jump to \(seconds) sec before it" }
        return "Skip to just before \(subject.buttonName ?? "it")"
    }

    /// The lead-in. A review's main button is the press, as between a friend's Margins: far off it hops to the lead-in, near it
    /// plays the Margin. Its quiet exit is Stop, which pauses (the episode plays on between a review's Margins, so
    /// "back to the episode" would be false). A plain moment plays on from the lead-in, so "Keep listening" is true.
    private func comingUpActions(ahead: String, stop: Action) -> [Action] {
        let playNow = Action(job: .playMomentNow, title: playNowTitle, hint: "Plays the Margin now, without waiting for the \(ahead).", prominence: .primary)
        guard run == .review else {
            return [
                playNow,
                startEarlier,
                Action(job: .keepListening, title: "Keep listening", hint: "Stops the lead-in. The \(ahead) carries on from here, as it was.", prominence: .quiet),
            ].compactMap { $0 }
        }
        if case .seekToLeadIn = nextPress {
            let seconds = leadInSeconds
            let hop = Action(job: .goToNextMargin, title: hopTitle(seconds: seconds), hint: "Moves the \(ahead) to about \(Self.span(seconds: seconds)) before this Margin.", prominence: .primary)
            return [hop, stop] // far off, a longer run-up would move the listener forward: no "Start a minute earlier"
        }
        return [playNow, startEarlier, stop].compactMap { $0 }
    }

    /// Between a friend's Margins the one button is the press the tap makes. No later Margin, no button.
    private func upNextAction(arrival: Arrival, ahead: String) -> Action? {
        let leadInSeconds = self.leadInSeconds
        switch nextPress {
        case .unavailable:
            return nil
        case .seekToLeadIn:
            if arrival == .onRequest {
                return Action(job: .goToNextMargin, title: "Hear it again", hint: "Moves the \(ahead) to about \(Self.span(seconds: leadInSeconds)) before this Margin, so you can hear it again.", prominence: .secondary)
            }
            return Action(job: .goToNextMargin, title: hopTitle(seconds: leadInSeconds), hint: "Moves the \(ahead) to about \(Self.span(seconds: leadInSeconds)) before the next Margin.", prominence: .secondary)
        case .playMarginNow:
            // A Margin the card calls heard says "Hear it again", whichever press the tap makes; the words and the button agree.
            if arrival == .onRequest {
                return Action(job: .goToNextMargin, title: "Hear it again", hint: "Plays this Margin again.", prominence: .secondary)
            }
            return Action(job: .goToNextMargin, title: playNowTitle, hint: "Plays the next Margin now.", prominence: .secondary)
        case .skipVoice:
            return Action(job: .goToNextMargin, title: "Next Margin", hint: "Goes on to the next Margin.", prominence: .secondary)
        }
    }
}
