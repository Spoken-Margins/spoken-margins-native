import Foundation

/// Which shared Margin a new Margin answers when the listener did not press Reply (#473, owner 2026-10-25).
/// A Margin recorded while a friend's shared Margin plays, or soon after it ends, is a reply to it; the listener can
/// switch it to an independent Margin (`MarginReplyChoice`). This is the decision, apart from the app model, so it
/// can be tested without a player: the model tells it when a shared Margin's voice starts and stops.
public struct SharedMarginReplyMemory: Equatable, Sendable {
    /// How long after a shared Margin's voice ends that a new Margin still answers it. Long enough to take a breath
    /// and press Add a Margin, short enough that a thought a minute later stands alone.
    public static let window: TimeInterval = 20

    private struct Heard: Equatable, Sendable {
        let draft: MarginReplyDraft
        let itemId: String
        var endedAt: Date?
    }

    private var heard: Heard?

    public init() {}

    /// A shared Margin's voice started. It replaces whatever was heard before: two Margins in a row, the later one is answered.
    public mutating func began(_ draft: MarginReplyDraft, itemId: String) {
        heard = Heard(draft: draft, itemId: itemId, endedAt: nil)
    }

    /// The voice stopped, finished or was cut. Only the first end counts, so a stop path that runs twice cannot stretch the window.
    public mutating func ended(at date: Date) {
        guard var current = heard, current.endedAt == nil else { return }
        current.endedAt = date
        heard = current
    }

    /// The window ends now, sounding or not: the source jumped away from the friend's Margin (a review's return, the next
    /// lead-in, a catch-up place given back), or the listener's own voice started, so a new Margin doesn't answer it (#5238).
    public mutating func forget() {
        heard = nil
    }

    /// The source reached the places of `prompts` while playing on (#6350): a friend's Margin other than the one heard
    /// means the listener has moved on, so a Margin started now no longer answers the one heard. Crossing the heard
    /// Margin itself, or a stop (it answers no one, #5475), changes nothing. Only places reached in play count: a Margin
    /// lying between the heard one and the playhead that the source never crossed since (the listener played the heard
    /// one from a list) keeps the window.
    public mutating func sourceReached(_ prompts: [ImportedCommentaryPrompt]) {
        guard let heard else { return }
        if prompts.contains(where: { !$0.layer.isStopLayer && !SharedMarginReplyTie.isParent(heard.draft.link, of: $0) }) {
            self.heard = nil
        }
    }

    /// The Margin a Margin started at `now` on `itemId` answers, if any.
    public func reply(forItem itemId: String, at now: Date) -> MarginReplyDraft? {
        guard let heard, heard.itemId == itemId else { return nil }
        guard let endedAt = heard.endedAt else { return heard.draft } // still sounding
        return max(0, now.timeIntervalSince(endedAt)) <= Self.window ? heard.draft : nil
    }
}

/// The reply a Margin starts with and whether the listener switched it to independent (#473). The suggestion is kept
/// so the switch can be undone, before or after saving.
public struct MarginReplyChoice: Equatable, Sendable {
    public private(set) var suggested: MarginReplyDraft?
    public private(set) var isIndependent = false

    public init(suggested: MarginReplyDraft? = nil) {
        self.suggested = suggested
    }

    /// What the Margin is saved as a reply to.
    public var effective: MarginReplyDraft? { isIndependent ? nil : suggested }

    /// False when there was never anything to answer.
    public var canToggle: Bool { suggested != nil }

    public mutating func toggle() {
        guard canToggle else { return }
        isIndependent.toggle()
    }

    /// The line the recording, writing and Margin screens show: whom the Margin answers, or that it is not a reply. An
    /// answer to a decision keeps its caption either way: its switch says whether it answers (#6345).
    public var caption: String? {
        guard let suggested else { return nil }
        return isIndependent && !suggested.answersDecision ? MarginReplyWords.notAReply : suggested.caption
    }

    /// Whether the suggestion is one of an assistant's decisions: the screens show its question and the switch
    /// "Answer this question" (#6345 Design).
    public var answersDecision: Bool { suggested?.answersDecision == true }

    /// The decision's question, for its own line under the caption. Nil for a friend's Margin.
    public var decisionQuestion: String? { answersDecision ? suggested?.parentText : nil }

    /// What the writing screen's empty editor asks (#3792). While the Margin answers a friend it names them, since the
    /// line above the editor already says "Replying to …" and "What do you want to remember?" would name a second job.
    /// A sender with no name reads "What do you want to say back?", never the stand-in label. Independent, or answering
    /// nobody, it is the ordinary question.
    public var writingPrompt: String {
        guard let reply = effective else { return Self.rememberPrompt }
        guard let name = MarginReplyWords.senderName(reply.parentSenderLabel) else { return MarginReplyWords.sayBackPrompt }
        return "What do you want to say to \(name)?"
    }

    public static let rememberPrompt = "What do you want to remember?"

    /// The control that switches it, named for what it does: "Stop replying" while it answers, "Reply to Sam" to undo
    /// it. The words carry the state, not colour alone (#3890).
    public var switchTitle: String? {
        guard let suggested else { return nil }
        if suggested.answersDecision { return MarginReplyWords.answerThisQuestionTitle }
        return isIndependent ? "Reply to \(MarginReplyWords.name(suggested.parentSenderLabel))" : MarginReplyWords.stopReplyingTitle
    }
}

/// Which shared Margin a Margin started now answers (#6350; the rule the #6345 Design calls "Tying an answer"). The answer
/// is fixed when the capture starts, never at save:
/// 1. A friend's Margin whose card is up (waiting for a tap, or playing) is the one answered. A stop's card answers no one.
/// 2. Otherwise the Margin heard in the last few seconds, which `SharedMarginReplyMemory` forgets as soon as the source
///    reaches another friend's Margin. On the owner's phone a reply recorded just past the sixth of six written Margins,
///    whose card was up, was tied to the fifth, heard seconds before.
public enum SharedMarginReplyTie {
    /// - Parameters:
    ///   - cardUp: the shared Margin whose card is showing now, waiting for a tap or playing.
    ///   - remembered: what `SharedMarginReplyMemory` holds for this item now.
    public static func reply(cardUp: ImportedCommentaryPrompt?, remembered: MarginReplyDraft?) -> MarginReplyDraft? {
        if let cardUp { return MarginReplyDraft(parent: cardUp.interjection, in: cardUp.layer) }
        return remembered
    }

    /// Whether `link` answers `prompt`'s Margin.
    public static func isParent(_ link: MarginReplyLink, of prompt: ImportedCommentaryPrompt) -> Bool {
        link.parent == MarginPacketIdentity(packageDigest: prompt.layer.packageDigest, packageScopedId: prompt.interjection.packageScopedId)
    }
}

/// A friend's card that was waiting for a tap when the listener started a Margin (#6350). The Margin holds it: its own
/// auto-play or expiry stops, so the friend's voice never starts over the recording or the writing, and the card can't
/// time out under it. On the owner's phone the sixth question's card lost its timer under a recording and rose again at
/// 100%. When the Margin is done, spoken or written, saved or cancelled, `settle` says what becomes of the card.
public struct HeldMarginCard: Equatable, Sendable {
    public let marginId: String
    /// The card's own style when it came up: a guided card plays by itself again, a tone card waits its 12 s again, and a
    /// card the listener jumped to keeps waiting with no timer.
    public let style: SharedMarginPromptStyle

    public init(marginId: String, style: SharedMarginPromptStyle) {
        self.marginId = marginId
        self.style = style
    }

    public enum Settlement: Equatable, Sendable {
        /// The card is no longer up (something else took the slot): nothing to do.
        case nothing
        /// The Margin answered it: the card goes, as its Skip does.
        case goes
        /// It wasn't answered ("Stop replying", a cancelled microphone request): it gets its own timer back.
        case resumes(SharedMarginPromptStyle)
    }

    /// - Parameters:
    ///   - pendingMarginId: the card up now, if any.
    ///   - answering: what the finished Margin answers (the reply link it was saved or cancelled with).
    ///   - parent: the held card's Margin, as a reply link names it.
    public func settle(pendingMarginId: String?, answering: MarginReplyLink?, parent: MarginPacketIdentity) -> Settlement {
        guard pendingMarginId == marginId else { return .nothing }
        if answering?.parent == parent { return .goes }
        return .resumes(style)
    }
}
