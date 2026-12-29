import Foundation

/// What the pinned Margin card on the Now screen says and offers (#3220, #3597). One card serves a review of new
/// Margins, "Play this moment" and a friend's Margin that plays by itself as the source reaches it, so the listener sees
/// one playback experience. Every stage has the same three parts: a headline, a line of detail and its buttons,
/// in the flattest rows that keep every title whole (#5707). The headline, the detail and the button titles all come from this one value, built from the stage and the
/// press the Next Margin button would make, so the words and the buttons cannot disagree. The view only draws them.
public struct PinnedMarginCard: Equatable, Sendable {
    /// Whose Margin the card is about.
    public enum Subject: Equatable, Sendable {
        case yours
        /// A friend's Margin, with the name on their layer when it has one.
        case friend(String?)
        /// A stop someone marked as worth hearing (#5475): the contributor's name (`by`), nil for "your AI", and who made it.
        case stop(String?, StopLayerReply.Maker)
        /// A quote link's note reached in play (#6376 screen 9, #6505), at its place in the listener's copy: never read
        /// aloud and never a friend's, so the card names no one ("Link note · about 31:05").
        case linkNote(atMs: Int?)

        /// Whether the card floats over the top of the pane instead of taking the pinned slot's room (#6653 audit; the
        /// owner's rule of 2026-12-18, #6478: a button moves only when the listener moved it). A link note's card comes up
        /// by itself when play reaches the note and leaves by itself 30 s later; in the slot it pushed the whole Now pane,
        /// the quote link card's Keep, ✕ and More and the Nearby Margins rows included, down and back up. Floating, it
        /// covers the pane's top for those 30 s instead, and its Dismiss takes it away.
        public var floatsOverPane: Bool {
            if case .linkNote = self { return true }
            return false
        }

        /// Whether this is a stop, not a Margin.
        public var isStop: Bool {
            if case .stop = self { return true }
            return false
        }

        /// The sender's cleaned name, nil for your own Margin and for a sender with no name.
        public var name: String? {
            switch self {
            case .yours, .linkNote: nil
            case .friend(let name): Self.cleaned(name)
            case .stop(let name, _):
                name.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        }

        /// The longest name a button carries, in characters. "Skip to just before " plus 14 characters is about three
        /// lines of a button at the largest text size; the full name of a long-named sender was six or seven (#4001).
        static let buttonNameLimit = 14

        /// The name as a button says it: the whole name when it is short, else its first word when that is short, else
        /// nil (the button then says "it", as it does for a sender with no name). "Cole" stays "Cole"; "Alexandria
        /// Bartholomew-Featherstonehaugh the Third" becomes "Alexandria". A first word that is only a title ("Dr.") or
        /// an article ("The") is no name, so those get "it" too.
        var buttonName: String? {
            guard let name else { return nil }
            if name.count <= Self.buttonNameLimit { return name }
            guard let first = name.split(whereSeparator: \.isWhitespace).first, first.count <= Self.buttonNameLimit,
                  !first.hasSuffix("."), !["the", "a", "an"].contains(first.lowercased()) else { return nil }
            return String(first)
        }

        /// The sender's name with every stand-in dropped, so a stand-in is never a name on the card. Besides the labels
        /// `SharedPacketArrival.senderName` knows, this drops "a friend" and "your friend", which the Timeline's
        /// `collectionLabel` puts on a Margin with no sender (#3597).
        public static func cleaned(_ label: String?) -> String? {
            guard let name = SharedPacketArrival.senderName(label) else { return nil }
            let folded = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return ["a friend", "your friend", "friend"].contains(folded) ? nil : name
        }

        /// "Margin from Cole". With no name, "Shared Margin": never "A friend" unless a friend is named.
        public var title: String {
            switch self {
            case .yours: "Your Margin"
            case .friend: name.map { "Margin from \($0)" } ?? "Shared Margin"
            case .stop(_, let maker): "Stop from \(name ?? (maker == .person ? "a friend" : "your AI"))"
            case .linkNote(let atMs): QuoteLinkNotes.eyebrow(timeMs: atMs, heard: false)
            }
        }

        /// "Loading Cole's Margin" (#3392's words), "Loading this Margin" with no name.
        public var loadingTitle: String {
            switch self {
            case .yours: "Loading your Margin"
            case .friend: name.map { "Loading \($0)'s Margin" } ?? "Loading this Margin"
            case .stop: "Loading this stop"
            case .linkNote: "Loading this link note"
            }
        }

        /// Whose words the iPhone's voice is reading: "Cole's words", or "this Margin" with no name.
        public var wordsOwner: String {
            switch self {
            case .yours: "your words"
            case .friend: name.map { "\($0)'s words" } ?? "this Margin"
            case .stop: "this stop's note"
            case .linkNote: "this link note"
            }
        }
    }

    public enum Stage: Equatable, Sendable {
        /// The voice is sounding.
        case speaking
        /// A friend's written Margin is being read aloud by the iPhone's voice, so the card never says the friend is speaking.
        case reading
        /// The listener paused the voice.
        case voicePaused
        /// The voice was asked for and is not sounding yet.
        case loading
        /// The voice could not play. The card offers Retry and Skip this Margin.
        case failed
        /// A lead-in is under way: the Margin plays when the source reaches it (or when the listener says so).
        case comingUp(msRemaining: Int?)
        /// A Margin is here and waits for the listener's tap (tone-only or jumped to).
        case waitingForTap
        /// The listener went to a friend's Margin that is never spoken (Skim or a Go-to, #4934): the source plays on and the card
        /// shows its words. `words` is nil when there is nothing to show; `isApproximate` says the place is a guess.
        case silentHere(words: String?, isApproximate: Bool)
        /// Between Margins of a friend's listen: the next one is `msRemaining` ahead, nil when that is not known.
        case upNext(msRemaining: Int?, arrival: Arrival)
        /// A friend just saved a Margin of their own: it can be sent with Share (`answerSaved`). `atMs` is its place in the
        /// source, nil on text; `sentTo` is who it would go to, nil on an introduction link, which names no one (#4784).
        case answerSaved(atMs: Int?, sentTo: String?)
        /// The listener's first written Margin was just saved (#4713, hear it land): nothing to play, so the card says it is
        /// pinned. `atMs` is its place in the source, nil on text. No buttons, except Change once the first-run "Where should
        /// your Margins go?" closed with the Margins kept in the app (`SavedHereNote.keptInApp`, #5554).
        case savedHere(atMs: Int?, note: SavedHereNote = .pinned)
        /// The last of a friend's Margins has played and none is ahead (`friendsLast`). `senders` is how many people's
        /// Margins the item holds; the subject names the one when there is one. `intro` when every one came through an
        /// introduction link (#4784): the card invites no answer to the sender.
        case lastMargin(senders: Int, intro: Bool = false)
        /// A catch-up run reached its natural end (#4785, `CatchUpRun`). `stillNew` counts the run's friend Margins still
        /// unheard; `allReplies` says every one answered the listener; `shareText` is what "Let Cole know" hands over;
        /// `placeBack` is the clock of the re-listen's place Play gives back (#5238), nil when none is owed.
        case caughtUp(stillNew: Int, allReplies: Bool, shareText: String, placeBack: String? = nil)

        /// The stage's case without its values, so a countdown or a voice clock ticking is not a new stage.
        public var kind: String { String(String(describing: self).prefix { $0 != "(" }) }

        /// Whether the card's Margin is sounding or about to sound, so on its side at accessibility sizes the card may take
        /// the pane down to Next Margin's room and the Now page under it is hidden (#5490 Design ruling, second amendment,
        /// 2026-12-22). A resting card (a countdown, the last Margin, a saved answer, a silent landing, a catch-up) leaves
        /// the page showing under it at the 75% cap: those hold the slot for the rest of a listen, and hiding the page then
        /// left a text item with no passage.
        public var holdsThePane: Bool {
            switch self {
            case .loading, .speaking, .reading, .voicePaused, .failed, .comingUp, .waitingForTap: true
            case .silentHere, .upNext, .answerSaved, .savedHere, .lastMargin, .caughtUp: false
            }
        }

        /// Whether the card can stay in this stage until the item's end, where the pill becomes the tall second-listen or
        /// share pill (#5490 Design ruling, eighth amendment, rule 3). The last Margin, a catch-up, a saved answer, a saved
        /// first Margin and a silent landing rest there whatever the listener's own Margins ahead are doing: scrubbing past
        /// them changes no stage (audit on 4f4fa0a). A countdown ends when the friend's Margin arrives, and a sounding or
        /// waiting card when its Margin is done, so those count the pill offered now.
        public var mayRestUntilItsEnd: Bool {
            switch self {
            case .silentHere, .answerSaved, .savedHere, .lastMargin, .caughtUp: true
            case .loading, .speaking, .reading, .voicePaused, .failed, .comingUp, .waitingForTap, .upNext: false
            }
        }
    }

    /// What happens when the source gets to the next Margin.
    public enum Arrival: Equatable, Sendable {
        /// Auto-play is on and the Margin is new to this run of the source: it plays by itself.
        case playsByItself
        /// Auto-play is off: a tone sounds and the listener taps Listen.
        case toneThenTap
        /// The Margin was announced already (a finished review, or heard before the listener scrubbed back), so
        /// reaching it plays nothing. Next Margin plays it.
        case onRequest
        /// The Margin was announced (the tone sounded, or it was dismissed) but its voice never played for this listener.
        /// Reaching it plays nothing, and the card never says they heard it.
        case announcedUnheard
        /// The Margin's layer is Fresh: the source never offers it. Next Margin plays it, with no lead-in to wait through.
        case waitsForYou

        /// What happens when the source reaches a Margin, from the same rules the offer uses: a Fresh layer is never
        /// offered, an announced Margin is not offered again, and otherwise the layer's own reveal mode decides
        /// (`SharedMarginPromptStyle`). Per Margin, never per item: layers on one source can differ.
        public static func forMargin(announced: Bool, heard: Bool, revealMode: ImportedCommentaryRevealMode?) -> Arrival {
            if revealMode == .fresh { return .waitsForYou }
            if announced { return heard ? .onRequest : .announcedUnheard }
            let style = SharedMarginPromptStyle.style(revealMode: revealMode, arrival: .crossed)
            return style.autoPlayAfterMs != nil ? .playsByItself : .toneThenTap
        }

        /// What happens when the source reaches `prompt`, from that Margin's own layer and the offer queue's memory, the
        /// same facts the offer uses. Announced is not heard: the tone sounded or the card was dismissed, and the voice may
        /// never have played. Only `firstHeardAt` says the listener heard it (#4310). `revealMode` replaces the layer's own
        /// when the listener's Autoplay setting changes how this Margin arrives (`MarginsAutoplaySetting`, #3216).
        public static func forMargin(
            _ prompt: ImportedCommentaryPrompt, offers: SharedMarginOfferQueue,
            revealMode: ImportedCommentaryRevealMode?? = nil
        ) -> Arrival {
            forMargin(
                announced: offers.announcedIDs.contains(prompt.id), heard: !prompt.interjection.isNewToListener,
                revealMode: revealMode ?? prompt.layer.revealMode)
        }
    }

    public let subject: Subject
    public let stage: Stage
    /// Which Margin of how many, "1 of 3". Nil when the card is not counting: one Margin is never "1 of 1".
    /// "3 of 5". On an assistant's question it is the question's place among its set's decisions (`Decision.place`), never
    /// the stop count the card was made with, so the card and the answer screens number a question alike (#6345).
    public var position: String? {
        if let decision, subject.isStop { return decision.place.map { "\($0.number) of \($0.count)" } }
        return listedPosition
    }
    /// The position the card was made with: a Margin's or stop's count, or a trail's.
    private let listedPosition: String?
    /// How far through the voice, "0:14 of 0:41", while it plays. Nil when the voice has no readable clock yet.
    public let voiceTime: String?
    /// What the open source is called: "Episode", "Article" or "PDF".
    public let noun: SourceNoun
    /// What the Next Margin button would do right now; `.unavailable` when there is no later Margin to go to.
    public let nextPress: NextMarginPress
    /// What kind of run the card sits in. A friend's Margin that plays by itself is `.none`.
    public let run: Run
    /// A can't-play listening chains its Margins with no lead-in between them, so the card never reaches the lead-in's
    /// quiet Stop. While its voice plays, Stop is the listener's only way out of the chain (pause leaves it armed).
    public let chainsWithoutLeadIn: Bool
    /// The run-up the sender chose for the Margin this card is about, nil for none (#4171). The card's "sec" cut-over and
    /// its hop buttons count from it rather than from the default.
    public let targetLeadInMs: Int?
    /// "Start a minute earlier" has somewhere to go (#4171): the model found a plan for this Margin
    /// (`MarginMomentSequence.startEarlierPlan`, or `StartEarlier.plan` for a Margin playing by itself). The card adds the
    /// button only in the stages the Design names, and never for the listener's own Margin or a can't-play listening.
    public let canStartEarlier: Bool
    /// The stop card's Next Stop title while the listener is on a collection's stop trail ("Next Stop", "Skip to Next
    /// Stop"), nil off the trail and on its last stop (#5872).
    public let stopTrailNext: String?

    /// The question when the card is about one of an assistant's decisions (#6345): its choices become the card's
    /// buttons, and the headline says the assistant asks. Nil for every other card.
    public var decision: Decision?

    /// The line the card draws under an assistant's question (`Decision.status`), in every stage that shows the question.
    /// Nil for every other card.
    public var decisionStatus: String? {
        guard let decision, subject.isStop else { return nil }
        switch stage {
        case .speaking, .reading, .voicePaused, .loading, .waitingForTap, .silentHere: return decision.status
        default: return nil
        }
    }

    /// An assistant's question on the card (#6345, Design "Screens"). The default is the one primary choice.
    public struct Decision: Equatable, Sendable {
        public var question: String
        public var options: [String]
        public var defaultOption: String?
        /// The choice the listener just tapped: the choices give way to "✓ Answered: …".
        public var answeredWith: String?
        /// The answer just saved from this card, while Undo can still delete it (`answerUndoSeconds`). Nil otherwise.
        public var undoMarginId: String?
        /// Where this question stands among its set's decisions ("2 of 3", `DecisionAnswers.place`), the count the
        /// recording and writing screens give it. Nil for a set's only decision. It is the card's `position`.
        public var place: DecisionAnswers.Place?

        public init(
            question: String, options: [String], defaultOption: String?, answeredWith: String? = nil, undoMarginId: String? = nil,
            place: DecisionAnswers.Place? = nil
        ) {
            self.question = question
            self.options = options
            self.defaultOption = defaultOption
            self.answeredWith = answeredWith
            self.undoMarginId = undoMarginId
            self.place = place
        }

        /// The line under the question, drawn as its own text so neither is cut to make room for the other (audit 4 on
        /// b687538): what was answered, or (no default) that it stays open. Nil while a question with a default waits.
        public var status: String? {
            if let answeredWith { return "\u{2713} Answered: \(answeredWith)" }
            if defaultOption == nil { return Self.noDefaultNote }
            return nil
        }

        public static let noDefaultNote = "No default: stays open until you answer."
    }

    /// How long a decision's card stays after a choice is tapped, with Undo (#6345 Design, "Choice tapped").
    public static let answerUndoSeconds: TimeInterval = 5

    /// This decision's card once `words` are saved as the answer `marginId` (#6345 Design, "Choice tapped"): the same
    /// headline and question, the choices given way to "✓ Answered: …", and Undo beside the way out. The card no longer
    /// waits for a tap or reads, so it stands like a card Skim landed on. Nil for any card that asks nothing.
    public func answered(with words: String, marginId: String) -> PinnedMarginCard? {
        guard var decision else { return nil }
        decision.answeredWith = decision.options.first { StopDecision.key($0) == StopDecision.key(words) } ?? words
        decision.undoMarginId = marginId
        return PinnedMarginCard(subject: subject, stage: .silentHere(words: nil, isApproximate: false), position: position, noun: noun,
                                decision: decision)
    }

    /// "Skip to the Margins" and a can't-play listening are a review: the Margins follow one another and Next Margin moves
    /// between them. "Play this moment" is a moment. A Margin that plays when the episode reaches it is in no run.
    public enum Run: Equatable, Sendable { case none, moment, review, hearItLand }

    public init(
        subject: Subject, stage: Stage, position: String? = nil, voiceTime: String? = nil,
        noun: SourceNoun = .episode, nextPress: NextMarginPress = .unavailable, run: Run = .none,
        chainsWithoutLeadIn: Bool = false, targetLeadInMs: Int? = nil, canStartEarlier: Bool = false,
        stopTrailNext: String? = nil, decision: Decision? = nil
    ) {
        self.stopTrailNext = stopTrailNext
        self.decision = decision
        self.targetLeadInMs = targetLeadInMs.map(SenderLeadIn.clamped)
        self.canStartEarlier = canStartEarlier
        self.run = run
        self.chainsWithoutLeadIn = chainsWithoutLeadIn
        self.subject = subject
        self.stage = stage
        self.listedPosition = position
        self.voiceTime = voiceTime
        self.noun = noun
        self.nextPress = nextPress
    }

    /// What a Margin waiting for a tap shows under its headline: what it says, so the listener can choose. Only when the
    /// listener chooses; a Margin that plays by itself after a beat keeps the card's own line, so the card does not
    /// change height when the voice starts. Capped so Listen and Dismiss stay on the screen.
    public static func waitingTranscript(_ transcript: String?, playsByItself: Bool) -> String? {
        guard !playsByItself, let said = transcript?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty else { return nil }
        return said.count <= 240 ? said : String(said.prefix(240)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// "0:14 of 0:41" from a voice clock, nil when the duration or the time is not a real number yet.
    public static func voiceTime(current: Double, duration: Double) -> String? {
        guard current.isFinite, duration.isFinite, duration > 0 else { return nil }
        let now = min(max(0, current), duration)
        return "\(clock(Int(now.rounded(.down)))) of \(clock(Int(duration.rounded(.up))))"
    }

    private static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    public static func position(_ index: Int, of count: Int) -> String? {
        count > 1 ? "\(index) of \(count)" : nil
    }

    /// What a `savedHere` card's second line and icon say (#5554 Design, Screen 4).
    public enum SavedHereNote: Equatable, Sendable {
        /// "That's yours now, pinned to this moment.", with a checkmark.
        case pinned
        /// "Kept in your Margins tab.", with the In the app row's tray, and a Change button.
        case keptInApp
    }

    public static let keptInAppDetail = "Kept in your Margins tab."

    /// The position drawn beside the headline: nil while an assistant's question names it in the headline
    /// ("Claude asks · 1 of 2"), so it is never there twice.
    public var trailingPosition: String? {
        guard let position else { return nil }
        return decision != nil && subject.isStop && headline.hasSuffix("asks \u{00B7} \(position)") ? nil : position
    }

    /// The card's headline (it wraps rather than being cut, #5707): "Margin from Cole", "Margin from Cole in 0:08".
    public var headline: String {
        let title = subject.title
        // An assistant's question: "Claude asks · 2 of 3" while it is up, whatever the voice is doing (#6345).
        if decision != nil, subject.isStop {
            switch stage {
            case .speaking, .reading, .voicePaused, .loading, .waitingForTap, .silentHere:
                return "\(subject.name ?? "Your AI") asks" + (position.map { " \u{00B7} \($0)" } ?? "")
            default: break
            }
        }
        switch stage {
        case .speaking, .reading: return title
        case .voicePaused: return "\(title) is paused"
        case .loading: return subject.loadingTitle
        case .failed: return "\(title) could not play"
        case .comingUp(let ms): return ms.map { "\(title) in \(Self.countdown($0))" } ?? "\(title) is coming up"
        case .waitingForTap: return "\(title) is here"
        case .silentHere(_, let isApproximate):
            // A link note's headline is its eyebrow, "Link note · about 31:05" (#6376 screen 9).
            if case .linkNote(let atMs) = subject { return QuoteLinkNotes.eyebrow(timeMs: atMs, heard: !isApproximate) }
            return "\(title) is \(isApproximate ? "about here" : "here")"
        case .upNext(let ms, let arrival): return upNextHeadline(msRemaining: ms, arrival: arrival)
        case .answerSaved(let atMs, _), .savedHere(let atMs, _):
            return "Your Margin is saved" + (atMs.map { " at \(SharedMarginReview.ReplyContext.clock($0))" } ?? "")
        case .lastMargin(let senders, _):
            if senders > 1 { return "That was the last of your friends' Margins" }
            return subject.name.map { "That was \($0)'s last Margin" } ?? "That was the last Margin"
        case .caughtUp(let stillNew, let allReplies, _, _):
            if stillNew == 0 { return subject.name.map { "You're caught up with \($0)" } ?? "You're caught up" }
            let noun = allReplies ? "replies" : "new Margins"
            return subject.name.map { "\($0)'s \(noun) have played" } ?? "The \(noun) have played"
        }
    }

    private func upNextHeadline(msRemaining ms: Int?, arrival: Arrival) -> String {
        // The listener's own Margins, waiting for the others to come round.
        if case .yours = subject { return ms.map { "Your next Margin \(Self.friendCountdown($0))" } ?? "Your next Margin is ahead" }
        if arrival == .onRequest { return "You've heard this one" }
        return ms.map { "Next Margin \(Self.friendCountdown($0, leadInMs: targetLeadInMs))" } ?? "Next Margin is ahead"
    }

    /// The word of `detail` that names a control drawn as an icon, so the card can draw that icon inline before it (#3905).
    /// The saved-answer card says "tap Share below"; the player's Share is the word "Share" at default text size and the
    /// share icon in its icons layouts (#5601), so the sentence shows the icon it points at. The words never change: this only says where the icon goes.
    /// Every other stage names no control.
    public var detailSymbolBefore: String? {
        if case .answerSaved(_, let sentTo) = stage, sentTo != nil { return "Share" }
        return nil
    }

    /// `detail` cut in two where `detailSymbolBefore` sits, for a view that draws the icon between the halves. The
    /// last occurrence is the one that counts: the friend's name comes earlier in the sentence and could be "Share".
    /// Nil when this stage names no control, or the word is missing from the line.
    public var detailAroundSymbol: (before: String, after: String)? {
        let line = detail
        guard let word = detailSymbolBefore, let found = line.range(of: word, options: .backwards) else { return nil }
        return (String(line[..<found.lowerBound]), String(line[found.lowerBound...]))
    }

    /// What the cards say about the listener's Margins on an introduction link (#4784): the link expects no answer, so
    /// nothing says the sender will hear them.
    public static let introStaysHere = "It stays on this phone unless you share it."

    /// The second line, which says what the source is doing, so the card keeps one shape in every stage.
    public var detail: String {
        let heading = self.noun.capitalized
        if let decision, subject.isStop {
            switch stage {
            // The question alone: what was answered, or that it stays open, is `decisionStatus`, a line of its own.
            case .speaking, .reading, .voicePaused, .loading, .waitingForTap, .silentHere: return decision.question
            default: break
            }
        }
        switch stage {
        case .speaking: return voiceTime.map { "\($0) · \(heading) paused while it plays." } ?? "\(heading) paused while it plays."
        case .reading: return "Your phone's voice is reading \(subject.wordsOwner)."
        case .voicePaused: return voiceTime.map { "\($0) · \(heading) stays paused." } ?? "\(heading) stays paused."
        case .loading: return "Hold on, this is getting ready."
        case .failed:
            return "Tap Retry, or skip this Margin."
        case .comingUp where run == .hearItLand: return "That's yours now, pinned to this moment."
        case .comingUp: return "It plays by itself when the \(self.noun.inSentence) gets there."
        case .waitingForTap: return "Tap Listen to hear it."
        case .silentHere(let words, _):
            // The words themselves, cut as a waiting card cuts them. Placeholder words ("Voice Margin at 12:34") say nothing.
            let shown = words.flatMap { SharedMarginPlaceholderWords.matches($0) ? nil : Self.waitingTranscript($0, playsByItself: false) }
            return shown ?? "Not read aloud. The \(noun.inSentence) plays on."
        case .savedHere(_, .keptInApp): return Self.keptInAppDetail
        case .savedHere(_, .pinned): return "That's yours now, pinned to this moment."
        case .answerSaved(_, let sentTo?): return "To send it to \(sentTo), tap Share below. You pick which of your Margins go."
        case .answerSaved(_, nil): return Self.introStaysHere
        case .lastMargin(_, true): return "Add a Margin of your own. \(Self.introStaysHere)"
        case .lastMargin(let senders, false):
            return "To answer\(senders > 1 ? " your friends" : subject.name.map { " \($0)" } ?? ""), add a Margin of your own."
        case .caughtUp(let stillNew, _, _, let placeBack):
            // Saying that no answer is owed is the point (#4785): never "add a Margin of your own" here.
            let line = stillNew == 0
                ? "That's everything new on this \(noun.inSentence). You don't need to answer."
                : stillNew == 1 ? "1 stays marked new." : "\(stillNew) stay marked new."
            // The re-listen's place the run kept (#5238): said before Play jumps there, so the jump is never a surprise.
            return placeBack.map { "\(line) Play picks up where you were, at \($0)." } ?? line
        case .upNext(let ms, let arrival):
            if case .yours = subject { return "Plays by itself when you get there." }
            switch arrival {
            case .playsByItself: return "Plays by itself when you get there."
            case .toneThenTap: return "You'll hear a tone. Tap Listen to hear it."
            case .announcedUnheard: return "It won't play by itself."
            case .onRequest: return ms.map { "It's \(Self.friendSpan($0, leadInMs: targetLeadInMs)) ahead and won't play by itself." } ?? "It won't play by itself."
            case .waitsForYou: return "This one waits for you."
            }
        }
    }

    /// "11 min" for a friend's Margin ahead, in whole minutes rounded up so it never promises an early arrival;
    /// "under 1 min" below a minute, then "15 sec" from the lead-in on (the last `leadInMs`, which is the sender's choice
    /// for this Margin when it made one, #4171, else `reviewLeadInMs`). It counts the source's own time, so it runs long
    /// at a speed above 1x. Never "0 min" (#3247).
    public static func friendSpan(_ ms: Int, leadInMs: Int? = nil) -> String {
        let ms = max(0, ms)
        if ms <= leadInMs ?? MarginMomentSequence.reviewLeadInMs {
            return "\(max(1, (ms + 999) / 1_000)) sec"
        }
        if ms < 60_000 { return "under 1 min" }
        return "\((ms + 59_999) / 60_000) min"
    }

    /// "in 11 min": `friendSpan` for a headline.
    public static func friendCountdown(_ ms: Int, leadInMs: Int? = nil) -> String { "in \(friendSpan(ms, leadInMs: leadInMs))" }

    /// Minutes and seconds, rounded up so the card never promises an early arrival.
    public static func countdown(_ ms: Int) -> String {
        let ms = max(0, ms)
        let seconds = ms / 1_000 + (ms % 1_000 == 0 ? 0 : 1)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// "Next Margin" (#3220, #460): the first press goes to the next Margin's lead-in, the second goes straight to the
/// Margin. The rule is on position only; the app does the seeking and the playing.
public enum NextMarginPress: Equatable, Sendable {
    /// Seek the episode to where the next Margin's lead-in starts. A friend's voice that is sounding stops first.
    case seekToLeadIn(mediaTimeMs: Int)
    /// Play the Margin now, skipping what is left of its lead-in.
    case playMarginNow
    /// A review's Margin voice is sounding and more Margins follow. Ending it plays the episode on from where the Margin
    /// ended; the card's button says "Skip this Margin", not "Next Margin", because the tap does not move ahead.
    case skipVoice
    /// There is no later Margin to go to.
    case unavailable

    public enum Context: Equatable, Sendable {
        /// A review or "Play this moment" is waiting at its lead-in. In a review the episode plays on between Margins,
        /// so `positionMs` and `targetMs` (the playhead and the Margin ahead, nil when not known) say how far off it is.
        /// `targetLeadInMs` is the run-up the sender chose for that Margin (#4171); nil for the review's own length.
        /// `runUpStartMs` is where the running review's run-up before the target starts
        /// (`MarginMomentSequence.targetRunUpStartMediaTimeMs`). When given it wins over `targetLeadInMs`, so a run-up
        /// the listener lengthened with "Start a minute earlier" (#4171) is not read as the default and offered a hop forward.
        case momentLeadIn(isReview: Bool, positionMs: Int? = nil, targetMs: Int? = nil, targetLeadInMs: Int? = nil, runUpStartMs: Int? = nil)
        /// A review's or moment's voice is sounding.
        case momentVoice(isReview: Bool, isLastMargin: Bool)
        /// No moment is running: the episode plays and a friend's Margins come as it reaches them. `positionMs` is the
        /// playhead, `nextMarginMs` the next friend's Margin after it, either nil when not known.
        /// `nextLeadInMs` is the run-up the sender chose for that Margin (#4171); nil for the review's own length.
        case sharedPlayback(positionMs: Int?, nextMarginMs: Int?, arrival: PinnedMarginCard.Arrival, nextLeadInMs: Int? = nil)
    }

    private static let leadInSlackMs = 1_000

    public static func press(_ context: Context) -> NextMarginPress {
        switch context {
        case .momentLeadIn(let isReview, let position, let target, let targetLeadInMs, let runUpStartMs):
            guard isReview else { return .unavailable }
            // The episode plays on between a review's Margins and nothing hops ahead by itself: the first press goes to the
            // next Margin's lead-in, the second plays the Margin. A second of slack, so the lead-in's own seek (which can
            // land a millisecond short) is not offered as a hop of its own.
            if let position, let target {
                let leadIn = runUpStartMs ?? MarginMomentSequence.leadInStartMediaTimeMs(
                    forTarget: MarginMomentAnchor(marginId: "next", mediaTimeMs: target, leadInMs: targetLeadInMs),
                    leadInMs: MarginMomentSequence.reviewLeadInMs
                )
                if position + leadInSlackMs < leadIn { return .seekToLeadIn(mediaTimeMs: max(0, leadIn)) }
            }
            return .playMarginNow
        case .momentVoice(let isReview, let isLastMargin):
            return isReview && !isLastMargin ? .skipVoice : .unavailable
        case .sharedPlayback(let position, let next, let arrival, let nextLeadInMs):
            guard let next else { return .unavailable }
            // A Fresh layer's Margin is never offered, so a lead-in would end in silence: go straight to it.
            if arrival == .waitsForYou { return .playMarginNow }
            let leadIn = MarginMomentSequence.leadInStartMediaTimeMs(
                forTarget: MarginMomentAnchor(marginId: "next", mediaTimeMs: next, leadInMs: nextLeadInMs),
                leadInMs: MarginMomentSequence.reviewLeadInMs
            )
            // Already inside the lead-in: this press is the second one. This also covers a voice that is sounding right
            // before a close Margin, so the press never seeks backwards into the Margin that is playing.
            if let position, position >= leadIn { return .playMarginNow }
            return .seekToLeadIn(mediaTimeMs: max(0, leadIn))
        }
    }

    /// The first Margin after the playhead, from the positions of a friend's Margins on the item.
    public static func nextMarginMs(after positionMs: Int?, among marginsMs: [Int]) -> Int? {
        guard let positionMs else { return marginsMs.min() }
        return marginsMs.filter { $0 > positionMs }.min()
    }
}

extension PinnedMarginCard {
    /// Which card is up and which stage it is in, without the clocks a stage carries: what changes when the card arrives,
    /// moves to another Margin or changes stage, and not as its countdown ticks. The player on its side holds the pill it
    /// counts a card's room for until this changes (#5490 Design ruling, eighth amendment, rule 3).
    public struct Phase: Equatable, Sendable {
        public let subject: Subject
        public let stage: String
        public let position: String?
    }

    public var phase: Phase {
        let name: String = switch stage {
        case .speaking: "speaking"
        case .reading: "reading"
        case .voicePaused: "voicePaused"
        case .loading: "loading"
        case .failed: "failed"
        case .comingUp: "comingUp"
        case .waitingForTap: "waitingForTap"
        case .silentHere: "silentHere"
        case .upNext: "upNext"
        case .answerSaved: "answerSaved"
        case .savedHere: "savedHere"
        case .lastMargin: "lastMargin"
        case .caughtUp: "caughtUp"
        }
        return Phase(subject: subject, stage: name, position: position)
    }
}
