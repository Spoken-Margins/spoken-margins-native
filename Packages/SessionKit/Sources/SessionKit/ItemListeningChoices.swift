import Foundation

/// What the item screen offers for starting to listen, and what each control is called (#3219).
///
/// An item with Margins a friend sent that the listener hasn't heard used to offer four ways in: a button reading
/// "Continue" (or "Start listening", "Replay", "Listen now"), a "New Margins to hear" dialog behind it, and
/// "Review new Margins" and "Review Margins" side by side. A friend who had just imported a packet could not tell
/// which to tap (owner, 2026-11-02). With unheard friend Margins the screen now offers two choices whose words never
/// change: "Play", the episode with the Margins playing in place (the 2026-10-31 call, #3059), or
/// "Skip to Cole's Margins · 3 min", each Margin with its lead-in. The words are the ones the owner reviewed on the
/// #3247 screens; the length came from the blind test there, where newcomers asked how long the Margins take.
/// Everything else keeps today's single button and words.
///
/// #4125 adds two states for a friend's Margins that sit behind the listener's saved place, where "Play" would
/// resume past them and they would never be heard. There the words follow the place, on purpose (the owner,
/// 2026-11-12: "play should do that"): "Hear Sam's Margins first · 1 min" plays them and carries on, and the second
/// choice is "Listen without them", or "Play from the start" when the place is the very end of the episode.
public struct ItemListeningChoices: Equatable, Sendable {
    public static let playTitle = "Play"

    /// One unheard friend Margin, as much of it as the choices need.
    public struct WaitingMargin: Equatable, Sendable {
        /// The name the sender's packet carries; empty when it carries none.
        public let senderName: String
        /// The recording's length, or nil for a written Margin, which the on-device voice reads aloud.
        public let audioDurationMs: Int?
        /// The words a written Margin is read from.
        public let transcript: String
        /// The id of the listener's own Margin this one answers, nil unless it is a reply to them (#3889).
        public let replyToYouParentId: String?
        /// A reply to one of the listener's own Margins, as opposed to a new Margin from the friend.
        public var isReplyToYou: Bool { replyToYouParentId != nil }

        /// A reply whose parent Margin is not in this Library (#4174): replies never carry the Margin they answer.
        public let parentMissing: Bool

        /// The run-up the sender chose for this Margin (#4171), nil for the review's own length.
        public let leadInMs: Int?

        public init(
            senderName: String, audioDurationMs: Int?, transcript: String, replyToYouParentId: String? = nil,
            parentMissing: Bool = false, leadInMs: Int? = nil
        ) {
            self.leadInMs = leadInMs.map(SenderLeadIn.clamped)
            self.senderName = senderName
            self.audioDurationMs = audioDurationMs
            self.transcript = transcript
            self.replyToYouParentId = replyToYouParentId
            self.parentMissing = parentMissing
        }
    }

    /// What a button does. The screen switches on this and decides nothing itself.
    public enum Action: Equatable, Sendable {
        /// Start the item: carry on its saved session, or begin one. Margins ahead of the place play in place.
        case play
        /// Review the waiting Margins, each with its lead-in. With `thenContinue`, carry on from the saved place
        /// when the last one has played; without it the review is all the listener asked for.
        case reviewNewMargins(thenContinue: Bool)
        /// Carry on from the saved place, leaving the waiting Margins new (the offer's "Listen without them").
        case continueWithout
        /// A new session at 0, leaving the waiting Margins new. They are then ahead and play in place.
        case startFromBeginning
        /// The listener's own Margins, one after another (#5637): the first one's moment (its lead-in, then the Margin),
        /// then Next Margin or Skim goes on to the next.
        case reviewOwnMargins
        /// A later draft's changed passages only, each after the Margin that asked for it (#6006).
        case hearChanges
    }

    /// "Hear what changed · 4 min" on a later draft (#6006), with what VoiceOver reads for it.
    public struct DraftChangesChoice: Equatable, Sendable {
        public let title: String
        public let accessibilityLabel: String

        public init(title: String, accessibilityLabel: String) {
            self.title = title
            self.accessibilityLabel = accessibilityLabel
        }

        public init(_ plan: DraftChangesPlan, playbackSpeed: Double = 1) {
            self.init(title: plan.buttonTitle(playbackSpeed: playbackSpeed),
                      accessibilityLabel: plan.buttonAccessibilityLabel(playbackSpeed: playbackSpeed))
        }
    }

    /// The second button on a draft whose changes lead (#6006).
    public static let wholeDraftTitle = "Play the whole draft"

    /// The big button's words.
    public let primaryTitle: String
    /// What VoiceOver reads for the big button when it isn't just its title; nil to read the title.
    public let primaryAccessibilityLabel: String?
    /// What the big button does.
    public let primaryAction: Action
    /// The second choice's words. Nil when the item has no unheard friend Margins, so there is nothing to choose.
    public let secondaryTitle: String?
    /// What VoiceOver reads for the second choice.
    public let secondaryAccessibilityLabel: String?
    /// What the second choice does; nil exactly when `secondaryTitle` is.
    public let secondaryAction: Action?

    /// The second choice's words when it is "Skip to <friend>'s Margins" (the state with nothing behind the place).
    public var marginsOnlyTitle: String? { secondaryAction == .reviewNewMargins(thenContinue: false) ? secondaryTitle : nil }
    /// What VoiceOver reads for that "Skip to …" choice: whose Margins, how many, and about how long.
    public var marginsOnlyAccessibilityLabel: String? {
        secondaryAction == .reviewNewMargins(thenContinue: false) ? secondaryAccessibilityLabel : nil
    }

    /// - Parameters:
    ///   - unheardFriendMargins: the friend Margins on this item that the listener can hear and hasn't.
    ///   - marginsBehindPlace: those of them that sit behind the place Play would resume (`PlayRule
    ///     .marginsBehindSavedPlace`), empty when none does or the place isn't known. The screen leaves it empty
    ///     for a listener who already turned the offer down in this run.
    ///   - placeIsAtEnd: that place is the end of the episode (`PlayRule.savedPlaceIsAtEnd`).
    ///   - hasFinishedSession: the item's session reached its end, so the plain button says "Replay".
    ///   - hasContinuationSession: the item has a session to carry on, so the plain button says "Continue".
    ///   - isPreparingAudio: the item's audio is still being made or fetched, so the plain button says "Listen now".
    ///   - catchUp: the item is finished and a new Margin answers one of the listener's own (#4785). It outranks every
    ///     other state: the big button plays only the new Margins and pauses after them.
    ///   - resumesShortOfEnd: in catch-up, the listener is part way through a re-listen (`PlayRule.startAction` resumes
    ///     a session under 99%), so the second choice is "Continue" rather than "Play from the start".
    ///   - ownParentDurationsMs: in catch-up, the length of each distinct own Margin the run plays before its reply.
    ///   - ownMargins: the listener's own placed, voiced Margins on this item (`WaitingMargin.own`). In the plain state
    ///     only (no friend's Margin waiting), they make the second button "Skip to your Margins · 3 min" (#5637).
    ///   - draftChanges: a later draft's "Hear what changed" (#6006). In the plain state only: on a draft not yet heard it
    ///     is the big button and "Play the whole draft" the second; once heard it is the second button, in place of the
    ///     listener's own Margins (still one tap away on the Margins tab). Not while the audio is still being made.
    public init(
        unheardFriendMargins: [WaitingMargin],
        marginsBehindPlace: [WaitingMargin] = [],
        placeIsAtEnd: Bool = false,
        hasFinishedSession: Bool,
        hasContinuationSession: Bool,
        isPreparingAudio: Bool,
        catchUp: ConversationCatchUp? = nil,
        resumesShortOfEnd: Bool = false,
        ownParentDurationsMs: [Int] = [],
        ownMargins: [WaitingMargin] = [],
        draftChanges: DraftChangesChoice? = nil
    ) {
        if let catchUp {
            // A turn in a conversation the listener is already in, on an item they finished: hear only that, then stop.
            let minutes = catchUp.minutes(ownParentDurationsMs: ownParentDurationsMs)
            primaryTitle = catchUp.bigButtonTitle(minutes: minutes)
            primaryAccessibilityLabel = catchUp.bigButtonAccessibilityLabel(minutes: minutes)
            primaryAction = .reviewNewMargins(thenContinue: false)
            if resumesShortOfEnd {
                secondaryTitle = "Continue"
                secondaryAccessibilityLabel = "Continue your listen. The new Margins stay new and play in place."
                secondaryAction = .play
            } else {
                secondaryTitle = "Play from the start"
                secondaryAccessibilityLabel = "Play from the start. The new Margins stay new and play in place."
                secondaryAction = .startFromBeginning
            }
        } else if !marginsBehindPlace.isEmpty {
            // Margins the episode would skip. The first button plays exactly these, then carries on, so the words
            // and the minutes are counted over them.
            let (whose, counted) = Self.describe(marginsBehindPlace)
            let minutes = Self.marginsOnlyMinutes(marginsBehindPlace)
            primaryTitle = "Hear \(whose) first · \(minutes) min"
            primaryAction = .reviewNewMargins(thenContinue: true)
            primaryAccessibilityLabel = "Hear \(whose) first, \(counted), about \(minutes) minute\(minutes == 1 ? "" : "s"), "
                + "then carry on from where you were."
            if placeIsAtEnd {
                secondaryTitle = "Play from the start"
                secondaryAccessibilityLabel = "Play from the start"
                secondaryAction = .startFromBeginning
            } else {
                secondaryTitle = "Listen without them"
                secondaryAccessibilityLabel = "Listen without them. \(Self.capitalizingFirst(whose)) stay new."
                secondaryAction = .continueWithout
            }
        } else if !unheardFriendMargins.isEmpty {
            // The same words whether or not the episode was heard, started or is still being prepared: the two
            // choices describe what will play, not where the listener is in the item.
            let (whose, counted) = Self.describe(unheardFriendMargins)
            let minutes = Self.marginsOnlyMinutes(unheardFriendMargins)
            primaryTitle = Self.playTitle
            primaryAccessibilityLabel = nil
            primaryAction = .play
            secondaryTitle = "Skip to \(whose) · \(minutes) min"
            secondaryAccessibilityLabel = "Skip to \(whose), \(counted), "
                + "about \(minutes) minute\(minutes == 1 ? "" : "s")"
            secondaryAction = .reviewNewMargins(thenContinue: false)
        } else if let draftChanges, !isPreparingAudio, !hasFinishedSession, !hasContinuationSession {
            // A new draft not yet heard: what changed leads, the whole draft is the second choice (#6006).
            primaryTitle = draftChanges.title
            primaryAccessibilityLabel = draftChanges.accessibilityLabel
            primaryAction = .hearChanges
            secondaryTitle = Self.wholeDraftTitle
            secondaryAccessibilityLabel = Self.wholeDraftTitle
            secondaryAction = .play
        } else {
            if isPreparingAudio {
                primaryTitle = "Listen now"
            } else if hasFinishedSession {
                primaryTitle = "Replay"
            } else {
                primaryTitle = hasContinuationSession ? "Continue" : "Start listening"
            }
            primaryAccessibilityLabel = nil
            primaryAction = .play
            if !isPreparingAudio, let draftChanges {
                secondaryTitle = draftChanges.title
                secondaryAccessibilityLabel = draftChanges.accessibilityLabel
                secondaryAction = .hearChanges
            } else if !isPreparingAudio, let own = SecondListen.own(ownMargins) {
                // No friend's offer uses the second button, so the listener's own Margins may (#5637). Not while the
                // audio is still being made: their moments need it, as "Listen now" does.
                secondaryTitle = own.title
                secondaryAccessibilityLabel = own.accessibilityLabel
                secondaryAction = .reviewOwnMargins
            } else {
                secondaryTitle = nil
                secondaryAccessibilityLabel = nil
                secondaryAction = nil
            }
        }
    }

    /// Whose they are and how many, for the words around `margins`. Replies only: "Sam's replies" (the reply, when
    /// there is one), counted as replies to the listener's Margins (#3889). Anything else keeps "Sam's Margins" and
    /// counts new Margins.
    static func describe(_ margins: [WaitingMargin]) -> (whose: String, counted: String) {
        let mix = FriendReplyMix(margins)
        let whose = mix.isAllReplies
            ? Self.whose(margins, noun: mix.replies == 1 ? "reply" : "replies")
            : Self.whoseMargins(margins)
        let counted = mix.hasReplies ? mix.spokenCount : "\(mix.total) new Margin\(mix.total == 1 ? "" : "s")"
        return (whose, counted)
    }

    private static func capitalizingFirst(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// "Cole's Margins" when one named friend sent them all; "the Margins" for several friends or none named.
    static func whoseMargins(_ margins: [WaitingMargin]) -> String {
        whose(margins, noun: "Margins")
    }

    /// "Cole's replies" when one named friend sent them all; "the replies" for several friends or none named.
    static func whose(_ margins: [WaitingMargin], noun: String) -> String {
        guard let name = FriendMarginsIntro.singleName(margins) else { return "the \(noun)" }
        return "\(name)'s \(noun)"
    }

    /// How long "Skip to …" takes, in whole minutes and never under one: each Margin, written ones at the on-device
    /// voice's pace, plus the review's lead-in before each (the sender's own length for a Margin that has one, #4171).
    /// `ownParentDurationsMs` adds the listener's own Margins a catch-up run plays before the replies to them (#4785).
    static func marginsOnlyMinutes(_ margins: [WaitingMargin], ownParentDurationsMs: [Int] = []) -> Int {
        let leadInMs = ListeningMoment.rule(for: .reviewNewMargins).leadInMs
        let marginsMs = margins.reduce(0) { sum, margin in
            sum + (margin.leadInMs ?? leadInMs) + max(0, margin.audioDurationMs ?? spokenLengthMs(of: margin.transcript))
        }
        let totalMs = marginsMs + ownParentDurationsMs.reduce(0) { $0 + max(0, $1) }
        return max(1, Int((Double(totalMs) / 60_000).rounded()))
    }

    /// About 2.5 words a second, the on-device voice's ordinary pace.
    static func spokenLengthMs(of text: String) -> Int {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        return words * 400
    }
}

extension ItemListeningChoices.WaitingMargin {
    /// One of the listener's own placed, voiced Margins, as "Skip to your Margins" counts it: its recording (or its
    /// words at the voice's pace) and the 30 s run-up its moment plays first ("Play this moment", Default 2).
    public static func own(audioDurationMs: Int?, transcript: String) -> Self {
        Self(senderName: "", audioDurationMs: audioDurationMs, transcript: transcript,
             leadInMs: ListeningMoment.rule(for: .playThisMoment).leadInMs)
    }
}

extension ItemListeningChoices {
    /// A second listen of an item's Margins (#5689, #5637): what the Next Margin pill offers once nothing is ahead, what
    /// the item screen's second button says for the listener's own Margins, and what "Hear them in order" does. The
    /// words are the item screen's own "Skip to …", so one action has one name (Default 3).
    public struct SecondListen: Equatable, Sendable {
        public enum Whose: Equatable, Sendable {
            /// Friends' Margins the listener hasn't heard: today's review (`reviewNewMargins`).
            case unheardFriends
            /// The listener's own Margins: the first one's moment.
            case own
            /// Friends' Margins already heard: the first thread's start.
            case heardFriends
        }

        public let whose: Whose
        /// "Skip to Sam's Margins · 2 min", "Skip to your Margins · 3 min", "Skip to the Margins · 4 min".
        public let title: String
        /// "Skip to your Margins, 3 Margins, about 3 minutes".
        public let accessibilityLabel: String

        /// The second listen, by priority (Design, builder answer 4): unheard friends' Margins win; with none, the
        /// listener's own; else friends' already heard. Nil when there are none of the three.
        public static func make(
            unheardFriendMargins: [WaitingMargin], ownMargins: [WaitingMargin], heardFriendMargins: [WaitingMargin]
        ) -> SecondListen? {
            if !unheardFriendMargins.isEmpty {
                let (whose, counted) = ItemListeningChoices.describe(unheardFriendMargins)
                let minutes = ItemListeningChoices.marginsOnlyMinutes(unheardFriendMargins)
                return SecondListen(
                    whose: .unheardFriends, title: "Skip to \(whose) · \(minutes) min",
                    accessibilityLabel: "Skip to \(whose), \(counted), about \(minutes) minute\(minutes == 1 ? "" : "s")")
            }
            if let own = own(ownMargins) { return own }
            guard !heardFriendMargins.isEmpty else { return nil }
            return words(.heardFriends, whose: "the Margins", heardFriendMargins)
        }

        /// "Skip to your Margins · N min", or nil with none.
        static func own(_ margins: [WaitingMargin]) -> SecondListen? {
            margins.isEmpty ? nil : words(.own, whose: "your Margins", margins)
        }

        private static func words(_ kind: Whose, whose: String, _ margins: [WaitingMargin]) -> SecondListen {
            let minutes = ItemListeningChoices.marginsOnlyMinutes(margins)
            let count = "\(margins.count) Margin\(margins.count == 1 ? "" : "s")"
            return SecondListen(
                whose: kind, title: "Skip to \(whose) · \(minutes) min",
                accessibilityLabel: "Skip to \(whose), \(count), about \(minutes) minute\(minutes == 1 ? "" : "s")")
        }

        /// The row a second listen of the listener's own or heard Margins starts from: the first own Margin that can
        /// start, or the first thread's first Margin that can (a reply when no thread's first can). Nil for unheard
        /// friends' Margins, which the review plays, and when nothing can start.
        public static func firstStart(
            _ whose: Whose, rows: [MarginsControlCenter.Row], canStart: (MarginsControlCenter.Row) -> Bool
        ) -> MarginsControlCenter.Row? {
            switch whose {
            case .unheardFriends: return nil
            case .own: return rows.first { $0.isYours && canStart($0) }
            case .heardFriends: return rows.first { $0.depth == 0 && canStart($0) } ?? rows.first(where: canStart)
            }
        }
    }
}

extension SharedMarginReview.Entry {
    /// This Margin as the item screen's choices see it (#3219).
    public var waitingMargin: ItemListeningChoices.WaitingMargin {
        ItemListeningChoices.WaitingMargin(interjection, in: layer, replyContext: replyContext)
    }
}

extension ItemListeningChoices.WaitingMargin {
    /// A friend's Margin as the item screen sees it, whether or not it can play (#5400): the review's entries and
    /// `FriendUnheardMargins` both build theirs here, so the intro words a Margin the same way from either list.
    init(_ interjection: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, replyContext: SharedMarginReview.ReplyContext?) {
        self.init(
            senderName: layer.displayLabel ?? "",
            audioDurationMs: interjection.audioDurationMs,
            transcript: interjection.approvedTranscript,
            replyToYouParentId: replyContext?.yoursParentId,
            parentMissing: replyContext?.parent == .missing,
            leadInMs: interjection.senderLeadInMs
        )
    }
}
