import Foundation

/// "Margins off for this listen" (#5689): one item heard on its own, then its Margins after. The owner asked for "a way
/// to toggle it off so you can just try to listen and metabolize the content, and then be able to listen to it again
/// with margins" (2026-12-02).
///
/// - Per item and per listen, never global: the standing Autoplay menu and the Now pane's switch are left alone and
///   apply again once this clears.
/// - Turned on by the arrival's "Episode first, Margins later" or the Next Margin pill's segment.
/// - Turned off by the pill, any explicit Margin start (a row's jump, "Skip to …", "Hear them in order", "Play this
///   moment"), the item reaching its end, Mark complete, or Replay. Seeks and the scrubber leave it on.
/// - Ends by itself 14 days after it started, so a half-heard item never stays quiet for good.
/// - Kept by the app in `UserDefaults` under `defaultsKey` (item id to start time), never in the database or a packet,
///   so a previous build ignores it.
///
/// Every automatic path asks `allowsAutomaticMargin(itemId:now:)`: a friend's Margin playing by itself, the tone, the
/// shared-Margin prompt and its card, the "New Margins to hear" offer on Continue, the playback screen opening on its
/// Margins pane, and Skim's Margin stops. Pure: no storage, no clock of its own.
public struct QuietListen: Equatable, Sendable {
    /// The `UserDefaults` key: a dictionary of item id to the time the quiet listen started (seconds since 1970).
    public static let defaultsKey = "marginsQuietItemIds"
    /// How long a quiet listen lasts untouched before it ends by itself (Design, builder answer 1).
    public static let expiry: TimeInterval = 14 * 24 * 60 * 60

    /// Why a quiet listen ended.
    public enum EndReason: String, CaseIterable, Equatable, Sendable {
        /// The listener tapped "Margins off" on the pill.
        case pill
        /// The listener started a Margin themselves: a row, "Skip to …", "Hear them in order", "Play this moment".
        case explicitMarginStart
        /// The player reached the end of the item, playing or scrubbed there.
        case endReached
        /// Mark complete.
        case markedComplete
        /// "Replay" on the item screen: a new listen starts with Margins on.
        case replay
    }

    /// When each quiet item's listen started.
    public private(set) var startedAt: [String: Date]

    public init(startedAt: [String: Date] = [:]) {
        self.startedAt = startedAt.filter { !$0.key.isEmpty }
    }

    /// From what the app stored under `defaultsKey`. Anything that isn't a dictionary of id to number reads as empty;
    /// a value that isn't a number is dropped.
    public init(stored: Any?) {
        var started: [String: Date] = [:]
        if let dictionary = stored as? [String: Any] {
            for (id, value) in dictionary where !id.isEmpty {
                if let seconds = (value as? Double) ?? (value as? Int).map(Double.init) ?? (value as? NSNumber)?.doubleValue {
                    started[id] = Date(timeIntervalSince1970: seconds)
                }
            }
        }
        self.init(startedAt: started)
    }

    /// What the app writes under `defaultsKey`.
    public var stored: [String: Double] { startedAt.mapValues(\.timeIntervalSince1970) }

    /// Whether `itemId` is in a quiet listen at `now`. One that started more than `expiry` ago has ended.
    public func isQuiet(itemId: String, now: Date) -> Bool {
        guard let started = startedAt[itemId] else { return false }
        return now.timeIntervalSince(started) < Self.expiry
    }

    /// Whether an automatic path may put a Margin to the listener: false only while the item is quiet.
    public func allowsAutomaticMargin(itemId: String, now: Date) -> Bool {
        !isQuiet(itemId: itemId, now: now)
    }

    /// Starts a quiet listen of `itemId` (again, restarting its 14 days).
    public mutating func start(itemId: String, at now: Date) {
        guard !itemId.isEmpty else { return }
        startedAt[itemId] = now
        prune(now: now)
    }

    /// Ends the quiet listen of `itemId`, for any reason. True when it was quiet, so the app writes and redraws only
    /// then.
    @discardableResult
    public mutating func end(itemId: String, reason: EndReason, now: Date) -> Bool {
        let wasQuiet = isQuiet(itemId: itemId, now: now)
        startedAt.removeValue(forKey: itemId) // an expired entry is tidied away too, without counting as an end
        return wasQuiet
    }

    /// Drops every quiet listen older than `expiry`.
    public mutating func prune(now: Date) {
        startedAt = startedAt.filter { now.timeIntervalSince($0.value) < Self.expiry }
    }

    /// One playback tick of a friend's Margins (the shared-Margin prompt, its tone, its card and its auto-play): the
    /// Margin `queue` offers, or nil. While the item is quiet nothing is offered and the queue is left untouched, so a
    /// Margin crossed in a quiet listen is still new to cross once Margins are on again (after a seek back, or on the
    /// next listen). Every tick goes through here, never straight to `queue.nextOffer`.
    public func offer(
        _ queue: inout SharedMarginOfferQueue, now: Date, previous: SessionSnapshot, current: SessionSnapshot,
        selectedItemID: String, canOffer: Bool, canReplaceCard: Bool = false,
        prompts: @autoclosure () -> [ImportedCommentaryPrompt]
    ) -> ImportedCommentaryPrompt? {
        guard allowsAutomaticMargin(itemId: selectedItemID, now: now) else { return nil }
        return queue.nextOffer(
            previous: previous, current: current, selectedItemID: selectedItemID, canOffer: canOffer,
            canReplaceCard: canReplaceCard, prompts: prompts())
    }

    /// Whether the player's state ends the quiet listen: at the end of the item, whether it played there or was scrubbed
    /// there (`ItemFinishedRule.atEndPercent`). Seeking back after the end changes nothing: the listen already ended.
    public static func reachedEnd(progressPercent: Int) -> Bool {
        progressPercent >= ItemFinishedRule.atEndPercent
    }
}

extension MarginsArrivalPreview {
    /// The arrival's third start (#5689): "Episode first, Margins later", "Article first, …", "PDF first, …". Any
    /// other source reads "Episode" (Design, builder answer 8).
    public static func quietStartLabel(noun: SourceNoun) -> String {
        "\(quietStartNoun(noun)) first, Margins later"
    }

    /// What VoiceOver reads for it: "Episode first. Sam's Margins stay quiet for this listen." Every friend with an
    /// unheard Margin is named when there is one; otherwise "The Margins".
    public static func quietStartAccessibilityLabel(noun: SourceNoun, rows: [MarginsControlCenter.Row]) -> String {
        var names: [String] = []
        for row in rows where row.hearing == .unheard && !names.contains(row.shownName) { names.append(row.shownName) }
        let whose = names.count == 1 && names[0] != MarginsControlCenter.Row.unnamedFriend ? "\(names[0])'s Margins" : "The Margins"
        return "\(quietStartNoun(noun)) first. \(whose) stay quiet for this listen."
    }

    private static func quietStartNoun(_ noun: SourceNoun) -> String {
        [SourceNoun.episode, .article, .pdf].contains(noun) ? noun.capitalized : SourceNoun.episode.capitalized
    }
}

/// The Next Margin pill's three states (#5689, #5637), by priority. The app reads the open item into this and draws it.
public enum NextMarginPillState: Equatable, Sendable {
    /// The item is quiet: "Margins off", one tap turns them on. Shown even on a text item and when no Margin has a time.
    case off
    /// Today's pill, with the leading segment that turns Margins off: "Next Margin in 1:18".
    case next(NextMarginSkip)
    /// Nothing ahead and a second listen is possible: "Skip to Sam's Margins · 2 min".
    case secondListen(ItemListeningChoices.SecondListen)
    /// At the item's end, the share callout (#6157): "Share replies with Shanti" or "Share your Margins".
    case share(EndShare)
    /// At the end of a friend's item, once nothing is left to share back and no friend's Margin is left unheard: "A good
    /// part next", which opens one or two of the catalog's tasters (#6490). Last of the end's shapes, so it never comes
    /// before the reply offer.
    case taster
    /// Nothing to show.
    case hidden

    /// What the pill offers to share at the item's end (#6157). The owner (2026-12-11): "when you get to the end of
    /// something, maybe that pill should become the share callout". It offers only something new, so it never nags:
    /// replies to a friend first, then Margins made on this listen; with neither the pill keeps its other shapes.
    public enum EndShare: Equatable, Sendable {
        /// "Share replies with Shanti": the listener has answered a named friend's Margin on this item.
        case replies(title: String)
        /// "Share your Margins": the listener made a Margin on this listen.
        case yourMargins
        /// "Send the paper back" (#5603): a paper marked as someone else's has Margins not yet sent back
        /// (`PaperBack.offers`). Unlike the other two it also shows while paused: the owner's "when they finish or stop".
        case paperBack

        public var title: String {
            switch self {
            case .replies(let title): title
            case .yourMargins: "Share your Margins"
            case .paperBack: PaperBack.title
            }
        }

        /// - Parameters:
        ///   - replyBack: the item's reply offer (`ReplyBackOffer.make`); only its replies to a named friend count here.
        ///   - sessionId: this playback session. A reply counts as one the friend hasn't got when it was made on this
        ///     listen, or was never put in a packet (`sharedAs` empty). `sharedAs` is written when the file is built, so a
        ///     cancelled Share also retires an older reply; a reply from an earlier listen that went into a packet never
        ///     takes the end over again (audit on 604a142), and the second listen's pill comes back there.
        ///   - madeMarginsThisListen: an active Margin of the listener's on the item was made in this playback session.
        ///   - offersPaperBack: `PaperBack.offers` for the item (#5603). It comes after a friend's replies, which are
        ///     owed to someone already waiting, and before "Share your Margins": on someone else's paper the copy with
        ///     comments is what the listener came to make.
        public static func decide(
            replyBack: ReplyBackOffer?, sessionId: String?, madeMarginsThisListen: Bool, offersPaperBack: Bool = false
        ) -> EndShare? {
            if let replyBack, replyBack.sharesReplies,
               replyBack.replies.contains(where: { $0.sessionId == sessionId || ($0.sharedAs ?? []).isEmpty }) {
                return .replies(title: replyBack.title)
            }
            if offersPaperBack { return .paperBack }
            return madeMarginsThisListen ? .yourMargins : nil
        }
    }

    /// - Parameters:
    ///   - isQuiet: the item is in a quiet listen (`QuietListen.isQuiet`).
    ///   - nextSkip: the Margin ahead, from `NextMarginSkip.next`; nil when none is.
    ///   - hasTimedMargins: some Margin that counts has a time, so "nothing ahead" means the playhead is past the last one.
    ///   - reachedEnd: the player is at the end of the item. On a text item, whose Margins have no times, only this says
    ///     the listen is over.
    ///   - secondListen: what a second listen would be (`ItemListeningChoices.secondListen`); nil when there is none.
    ///   - canStartSecondListen: some Margin of that second listen can start (placed and offered). Without one the pill
    ///     hides rather than offer a press that does nothing.
    ///   - endShare: what to share at the end (`EndShare.decide`); shown once `reachedEnd`, and `.paperBack` also while
    ///     `isPaused` (#5603).
    ///   - isPaused: the listener stopped on this item (paused, not at the end).
    ///   - offersTaster: a friend's item with tasters to offer (`FriendEndTasters.pick` not empty); shown only once
    ///     `reachedEnd`, and only when no share callout and no second listen of a friend's unheard Margins is due (#6490).
    public static func resolve(
        isQuiet: Bool, nextSkip: NextMarginSkip?, hasTimedMargins: Bool, reachedEnd: Bool,
        secondListen: ItemListeningChoices.SecondListen?, canStartSecondListen: Bool, endShare: EndShare? = nil,
        isPaused: Bool = false, offersTaster: Bool = false
    ) -> NextMarginPillState {
        if isQuiet { return .off }
        if isPaused, endShare == .paperBack { return .share(.paperBack) } // "when they finish or stop" (#5603)
        if let nextSkip { return .next(nextSkip) }
        if reachedEnd, let endShare { return .share(endShare) } // the end's share callout comes before a second listen (#6157)
        // What a friend was sent comes first: their unheard Margins, then "A good part next" (#6490). A second listen of
        // Margins already heard is the listener's own going back; at a friend's item's end the taster takes its place.
        let taster: NextMarginPillState = reachedEnd && offersTaster ? .taster : .hidden
        guard let secondListen, canStartSecondListen else { return taster }
        if taster == .taster, secondListen.whose != .unheardFriends { return taster }
        // Margins already heard (your own, a friend's heard ones) sit behind the playhead once nothing is ahead, so
        // mid-listen they would only send the listener back: they wait for the end (#5794). A friend's unheard ones
        // still show past the last Margin, since the listener hasn't heard them yet.
        let mayShow = secondListen.whose == .unheardFriends ? hasTimedMargins || reachedEnd : reachedEnd
        if mayShow { return .secondListen(secondListen) }
        return taster
    }
}
