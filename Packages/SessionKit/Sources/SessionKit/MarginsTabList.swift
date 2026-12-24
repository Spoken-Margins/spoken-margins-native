import Foundation

/// How the Margins tab and the arrival preview lay out `MarginsControlCenter.rows` (owner's prototype v3, 2026-11-17,
/// part of #3216): threads, their indent, who a deep reply answers, the filter, and which way a row's jump goes. The
/// rules about heard, words and lead-ins stay in `MarginsControlCenter`; this only arranges its rows for the views.
public enum MarginsTabList {
    /// One row as the list draws it.
    public struct Entry: Equatable, Sendable, Identifiable {
        public let row: MarginsControlCenter.Row
        /// A reply. Replies are indented once, however deep they go, so a long chain never squeezes.
        public var isReply: Bool { row.depth > 0 }
        /// Who a reply below the first level answers ("to Sam"). Nil for a thread's first Margin and its direct replies,
        /// whose place under the parent already says it.
        public let replyTo: String?
        public var id: String { row.id }
    }

    /// One thread: its first Margin, then every reply under it in order.
    public struct Thread: Equatable, Sendable, Identifiable {
        public let entries: [Entry]
        public var root: Entry { entries[0] }
        public var id: String { root.id }
    }

    /// Splits rows (already in thread order) into threads, and names the Margin each deep reply answers.
    public static func threads(_ rows: [MarginsControlCenter.Row]) -> [Thread] {
        var threads: [[Entry]] = []
        // The nearest row seen at each depth: a reply's parent is the last row one level up.
        var lastAtDepth: [Int: MarginsControlCenter.Row] = [:]
        for row in rows {
            if row.depth == 0 || threads.isEmpty {
                threads.append([])
                lastAtDepth.removeAll()
            }
            let parent = row.depth > 0 ? lastAtDepth[row.depth - 1] : nil
            let replyTo = row.depth >= 2 ? parent?.shownName : nil
            threads[threads.count - 1].append(Entry(row: row, replyTo: replyTo))
            lastAtDepth[row.depth] = row
            lastAtDepth = lastAtDepth.filter { $0.key <= row.depth }
        }
        return threads.map(Thread.init(entries:))
    }

    /// The threads a filter keeps: Mine keeps a thread holding any of your Margins, Shared one holding any friend's.
    /// A thread is kept or dropped whole, so a reply is never shown without what it answers.
    public static func filter(_ threads: [Thread], _ filter: PlaybackMarginsList.Filter) -> [Thread] {
        switch filter {
        case .all: threads
        case .mine: threads.filter { $0.entries.contains { $0.row.isYours } }
        case .shared: threads.filter { $0.entries.contains { !$0.row.isYours } }
        }
    }

    /// A friend's Margins among `rows`, and who sent them (#5706): what the Margins tab counts and what the pane's count
    /// line names. One rule for both, so the tab's number is the friend rows that Shared lists.
    public static func friendMargins(_ rows: [MarginsControlCenter.Row]) -> FriendMargins {
        let friends = rows.filter(FriendMargins.isFriend)
        // One sender per name: rows carry no layer id, so two friends with the same name read as one (Default 9).
        let senders = SharedMarginTally.mergedSenders(friends.map { SharedMarginTally.Sender(name: $0.senderLabel, count: 1) })
        return FriendMargins(count: friends.count, senders: senders)
    }

    /// The same count straight from the item, for the playback screen's tab, which redraws on every clock tick: the rows
    /// `MarginsControlCenter.rows(item:hiddenSenders:)` would mark as a friend's, without building their threads.
    /// `FriendMarginsCountTests` holds the two equal.
    public static func friendMargins(item: ItemDetailState, hiddenSenders: HiddenSenders = HiddenSenders()) -> FriendMargins {
        let layers = hiddenSenders.visible(item.importedCommentaryLayers.filter {
            $0.itemId == item.id && $0.deletedAt == nil && !$0.isStopLayer
        })
        var seen = Set<String>()
        var senders: [SharedMarginTally.Sender] = []
        for layer in layers {
            let margins = hiddenSenders.visible(item.importedCommentaryInterjections[layer.id] ?? [])
            let count = margins.filter { $0.layerId == layer.id && seen.insert($0.id).inserted }.count
            senders.append(SharedMarginTally.Sender(name: MarginLayerSynthesis.label(layer.displayLabel), count: count))
        }
        return FriendMargins(count: seen.count, senders: SharedMarginTally.mergedSenders(senders))
    }

    /// Which way "Jump to this Margin" goes from the playhead: its skip icon points forward or back.
    public enum JumpDirection: Equatable, Sendable {
        case forward
        case backward
    }

    /// Forward when the row's jump target (its lead-in) is ahead of the playhead, back otherwise. An unplaced Margin
    /// has nowhere to go and reads as forward.
    /// `playheadMs` is on `clock`, the source's Margin clock: on an article read aloud on the device the row's lead-in
    /// is found where its passage is read, not by a time it doesn't have (#6775).
    public static func jumpDirection(
        _ row: MarginsControlCenter.Row, playheadMs: Int, clock: MarginMomentClock = .media
    ) -> JumpDirection {
        guard let target = row.startHereMs(on: clock) else { return .forward }
        return target > playheadMs ? .forward : .backward
    }
}

/// A friend's Margins on an item, and who sent them (#5706). A friend's row is one that isn't yours and isn't an AI
/// stop (#5475): a reply of yours in a friend's thread is yours, and a stop set comes from your AI, not a friend. The
/// Margins tab used to count every imported Margin, stops included, while the pane's count held yours too, so a listener
/// read "Margins 4" over "6 Margins" and couldn't tell why.
public struct FriendMargins: Equatable, Sendable {
    public let count: Int
    /// Merged and ordered as the Library row orders them (`SharedMarginTally.mergedSenders`).
    public let senders: [SharedMarginTally.Sender]

    public static let none = FriendMargins(count: 0, senders: [])

    public init(count: Int, senders: [SharedMarginTally.Sender]) {
        self.count = max(0, count)
        self.senders = senders
    }

    public static func isFriend(_ row: MarginsControlCenter.Row) -> Bool { !row.isYours && !row.isStop }

    /// "Ada", "Ada and Sam", "3 friends": the Library row's words, a long name cut.
    public var who: String { SharedMarginTally.whoWords(senders, spoken: false) }
    /// The same with whole names, for VoiceOver.
    public var whoSpoken: String { SharedMarginTally.whoWords(senders, spoken: true) }
    /// For a line too narrow for two names: "2 friends". Otherwise `who`.
    public var whoShort: String { senders.count == 2 && senders.contains(where: \.isNamed) ? "2 friends" : who }
}

/// The arrival preview (owner's prototype v3): its own screen before listening starts, a welcome line over the same
/// list as the Margins tab, and the two start choices pinned at the bottom.
public enum MarginsArrivalPreview {
    /// Shown when an item has friends' Margins the listener hasn't heard and they haven't started it yet: no place to
    /// carry on from and no finished listen. A listener with a place keeps Continue, and the item opens on the playback
    /// screen's Margins tab instead: the preview only offers 0:00 or the Margins.
    public static func shows(_ rows: [MarginsControlCenter.Row], resumePlace: Position?, hasFinishedSession: Bool) -> Bool {
        let hasPlace = resumePlace.map { ($0.mediaTimeMs ?? 0) > 0 || $0.charOffset > 0 } ?? false
        return MarginsControlCenter.opensOnMarginsTab(rows) && !hasFinishedSession && !hasPlace
    }

    /// "Sam and Priya left 5 Margins": every friend with an unheard Margin, in list order, and how many are unheard.
    public static func welcomeLine(_ rows: [MarginsControlCenter.Row]) -> String {
        let unheard = rows.filter { $0.hearing == .unheard }
        var names: [String] = []
        for row in unheard where !names.contains(row.shownName) { names.append(row.shownName) }
        let who: String
        switch names.count {
        case 0: who = MarginsControlCenter.Row.unnamedFriend
        case 1: who = names[0]
        default: who = names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
        let count = unheard.count
        return "\(who) left \(count) \(count == 1 ? "Margin" : "Margins")"
    }

    /// The line under the welcome.
    public static let explanation = "A Margin is a note left at a moment in this episode. You'll hear each one there."

    /// The Margin "Start with unheard Margins" goes to: the first unheard one that can start. Rows the list shows but
    /// can't start yet (read before the Margins list arrives, or turned off) are passed over, and nil disables the
    /// button, so a press never closes the preview with nothing playing.
    public static func startWithUnheard(
        _ rows: [MarginsControlCenter.Row], canStart: (MarginsControlCenter.Row) -> Bool
    ) -> MarginsControlCenter.Row? {
        rows.first { $0.hearing == .unheard && canStart($0) }
    }
}

extension MarginsControlCenter {
    /// The rows that count for the arrival preview, for opening on the Margins tab and for Next Margin: your own, and a
    /// friend's only when its layer is on and the Margin has a place (`SharedMarginPrompts.isLayerPlaceEligible`). The
    /// list itself still shows a turned-off friend's rows, dimmed; they just don't open anything or start anything.
    public static func countedRows(
        _ rows: [Row], layers: [ImportedCommentaryLayer], importedMargins: [ImportedCommentaryInterjection]
    ) -> [Row] {
        let layerById = Dictionary(layers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let eligible = Set(importedMargins.filter { margin in
            layerById[margin.layerId].map { SharedMarginPrompts.isLayerPlaceEligible($0, records: [margin]) } ?? false
        }.map(\.id))
        return rows.filter { row in
            if case .imported(let id) = row.reference { return eligible.contains(id) }
            return true
        }
    }
}

/// Which pane the playback screen opens on. An item with friends' Margins the listener hasn't heard opens on its
/// Margins tab (`MarginsControlCenter.opensOnMarginsTab`), unless the open came from a go-to that asked for Now: a
/// friend's Margin never read aloud lands with its words on Now's card (#4934), and a Margin's moment started from
/// outside the playback screen lands on Now (#3961). The screen is rebuilt on every open, after the go-to asked, so the
/// request is kept here for that item; the open uses it up, and leaving the screen drops one no open used.
///
/// The screen is also rebuilt when it comes back from recording or writing a Margin, the permission prompt or the full
/// Timeline. That is not an open, so only the first build for an item counts (#5680 audit on e3f9af2, finding 2): the item
/// it opened on is kept until the listener leaves playback for the Library or the item's screen (`leftPlayback`).
public struct PlaybackOpeningPane: Equatable, Sendable {
    private var nowRequestedItemId: String?
    private var openedItemId: String?

    public init() {}

    public mutating func requestNow(itemId: String) { nowRequestedItemId = itemId }

    /// - Parameter cardShown: a card the listener has to answer or is hearing is pinned at the top of Now as the screen
    ///   opens (`cardHoldsNow`). Only Now draws it, so the open stays there: switching to Margins would hide it (#5728; the
    ///   same reason a go-to that lands with a card switches to Now, #4934).
    public mutating func opensOnMarginsTab(itemId: String, rows: [MarginsControlCenter.Row], cardShown: Bool = false) -> Bool {
        let rebuilt = openedItemId == itemId
        openedItemId = itemId
        if nowRequestedItemId == itemId {
            nowRequestedItemId = nil
            return false
        }
        guard !rebuilt, !cardShown else { return false }
        return MarginsControlCenter.opensOnMarginsTab(rows)
    }

    /// The playback screen went away. A Now request no open used is dropped; the item it opened on is kept, since a
    /// rebuild after a recording or the full Timeline is not a new open.
    public mutating func screenClosed() { nowRequestedItemId = nil }

    /// The listener left playback for the Library or an item's screen: the next build of the playback screen is an open.
    public mutating func leftPlayback() {
        openedItemId = nil
        nowRequestedItemId = nil
    }

    /// Whether a go-to's Now request moves a playback screen already showing to Now. A jump from the Margins tab stays
    /// there, where its row shows it playing (prototype v3), unless the go-to landed with a card to read, which only Now
    /// draws: a friend's silent Margin, or your own written one (#4934, #4938).
    public static func nowRequestSwitchesPane(onMarginsTab: Bool, landingCardShown: Bool) -> Bool {
        !onMarginsTab || landingCardShown
    }

    /// Whether the card pinned on Now keeps an open there: a friend's Margin waiting for Listen or Dismiss, one playing, a
    /// Margin's moment or a review the listener started (its lead-in counting down, or its voice), or a silent Margin's
    /// words the listener landed on. Not the slot's standing cards (a friend's next Margin counting down, their last one,
    /// caught up, saved): those are up for nearly every friend's item, and counting them would end the open on Margins that
    /// item exists for (owner, 2026-11-17; #5738 audit).
    ///
    /// - Parameter momentRunning: a review or moment whose card is in its lead-in or playing a Margin, as "Hear new Margins
    ///   first" and "Skip to Sam's Margin" start before the screen opens. Its Play now, Skip and Stop are only on Now's card,
    ///   so an open on Margins hid them and the lead-in with them (#5764, #5765, #5766: J9 and J14 found no card).
    public static func cardHoldsNow(
        friendsMarginWaiting: Bool, friendsMarginPlaying: Bool, momentRunning: Bool, silentLandingShown: Bool
    ) -> Bool {
        friendsMarginWaiting || friendsMarginPlaying || momentRunning || silentLandingShown
    }
}

/// Room the playback tabs leave at the bottom of their scrolling content so the last row can scroll clear of the
/// floating Next Margin pill (owner's prototype v3, #3216).
public enum NextMarginPillClearance {
    public static let points: Double = 60

    /// The bottom content margin for the pane showing: none while the Timeline editor has the keyboard (the dock and the
    /// pill are hidden), and none on Now, which leaves its room at the end of its page instead (`pageEnd`). As a margin on
    /// Now's scroll view it stacked on Back to playing's band (0 pt of page above it in landscape on a small phone at
    /// accessibility sizes), and on hosted runs its mere presence made the dock and the page re-divide the screen: the text
    /// area moved 116 to 126 pt as the band came and went, and with a friend's card play/pause ended past the window
    /// (#5728; branch-t3 on main d742dfb failed, the same tree without this margin on Now passed). Timeline and Margins
    /// keep it.
    public static func bottom(dockHidden: Bool, onNow: Bool) -> Double {
        dockHidden || onNow ? 0 : points
    }

    /// The room Now's page leaves at its own end, below its last row, so that row scrolls clear of the pill: a podcast's
    /// last Nearby Margins row, the first-Margin card's Dismiss, or the end of a scene while its lit sentence shows (#5728
    /// audit). It only lengthens the page, never shrinks the scroll view, and stays the same whether Back to playing
    /// shows or not, so neither the band nor the pill coming and going moves the page. Other panes leave theirs as a
    /// margin (`bottom`).
    public static func pageEnd(dockHidden: Bool, onNow: Bool) -> Double {
        onNow && !dockHidden ? points : 0
    }
}

extension NextMarginSkip {
    /// What the Next Margin press does. It never moves the playhead back (`NextMarginSkip`).
    public enum Press: Equatable, Sendable {
        /// Before the lead-in: start the Margin's moment from its lead-in, as the row's jump does.
        case startFromLeadIn
        /// Inside a friend's lead-in: play the friend's Margin now.
        case playFriendsMarginNow
        /// Inside the lead-in of a Margin whose moment is already running: play it now (`playTargetNow`).
        case playMomentNow
        /// Inside the lead-in of a Margin whose go-to lands on the Margin itself (a friend's Margin never read aloud, your
        /// own written one): the row's go-to, which shows the Margin's card and marks a friend's heard (#4934, #4938).
        case goToMargin
        /// Inside the lead-in of your own spoken Margin: start its moment and play the Margin now, so it is heard there.
        case startMomentAtMargin
        /// Inside the lead-in otherwise (a friend's voiced Margin that can't play now): seek to the Margin and play on.
        case seek(toMs: Int)
    }

    /// The Margin the press lands on, as the app knows it.
    public struct Target: Equatable, Sendable {
        /// How the row's own go-to reaches the Margin.
        public enum GoTo: Equatable, Sendable {
            /// Straight to the Margin's place, with no lead-in: a friend's Margin never read aloud, your own written one.
            case landsOnMargin
            /// Your own spoken Margin's moment.
            case yourMoment
            /// A friend's voiced Margin's moment.
            case friendsMoment
        }

        public let goTo: GoTo
        /// The run-up the go-to's moment starts with (`MarginMomentSequence.effectiveLeadInMs`); 0 for `.landsOnMargin`.
        public let momentLeadInMs: Int
        public let friendsMarginCanPlayNow: Bool
        public let momentRunsForTarget: Bool

        public init(goTo: GoTo, momentLeadInMs: Int, friendsMarginCanPlayNow: Bool = false, momentRunsForTarget: Bool = false) {
            self.goTo = goTo
            self.momentLeadInMs = goTo == .landsOnMargin ? 0 : max(0, momentLeadInMs)
            self.friendsMarginCanPlayNow = friendsMarginCanPlayNow
            self.momentRunsForTarget = momentRunsForTarget
        }
    }

    /// The press for this skip. A moment starts at its own lead-in, which can be longer than the pill's 20 s (a sender's
    /// chosen length, up to 300 s, or a moment's 30 s). Starting it from behind the playhead would move the playhead back,
    /// so once the playhead is inside that run-up the press goes into the Margin itself instead (#5680 audit on e3f9af2,
    /// findings 1 and 3). Each way in does what the row's own go-to does there, so none of them drifts apart (#4934).
    public func press(playheadMs: Int, target: Target) -> Press {
        let momentStartMs = max(0, marginTimeMs - target.momentLeadInMs)
        let startsBehindPlayhead = target.goTo != .landsOnMargin && momentStartMs < playheadMs
        guard action == .playMargin || startsBehindPlayhead else { return .startFromLeadIn }
        if target.friendsMarginCanPlayNow { return .playFriendsMarginNow }
        if target.momentRunsForTarget { return .playMomentNow }
        switch target.goTo {
        case .landsOnMargin: return .goToMargin
        case .yourMoment: return .startMomentAtMargin
        case .friendsMoment: return .seek(toMs: marginTimeMs)
        }
    }
}

/// The Margins tab's Autoplay menu wired through the existing auto-play path. Today's setting is per layer: `.guided`
/// plays a friend's Margin by itself, `.companion` sounds a tone. "Unheard" is `.guided` that treats a Margin the
/// listener already heard as `.companion`; "All" is `.guided` as before; "Off" is `.companion`. No new reveal mode is
/// stored, so a database written by this build still opens in the last shipped build.
public enum MarginsAutoplaySetting {
    /// The menu's value from the layers' auto-play state and the listener's "include heard" preference.
    public static func current(autoPlayOn: Bool, includesHeard: Bool) -> MarginsControlCenter.Autoplay {
        guard autoPlayOn else { return .none }
        return includesHeard ? .all : .unheard
    }

    /// What choosing `autoplay` writes: whether the layers auto-play, and whether heard Margins play too.
    public static func writes(_ autoplay: MarginsControlCenter.Autoplay) -> (autoPlayOn: Bool, includesHeard: Bool) {
        switch autoplay {
        case .unheard: (true, false)
        case .all: (true, true)
        case .none: (false, false)
        }
    }

    /// The reveal mode the prompt acts on for one Margin. Only a heard Margin under "Unheard" changes: it gets the tone.
    public static func revealMode(
        _ layerMode: ImportedCommentaryRevealMode?, heard: Bool, includesHeard: Bool
    ) -> ImportedCommentaryRevealMode? {
        if layerMode == .guided, heard, !includesHeard { return .companion }
        return layerMode
    }
}

extension MarginsControlCenter.Row {
    /// What a friend's row says when the file names nobody.
    public static let unnamedFriend = "A friend"

    /// The name the list shows: your own label as it is, a friend's through `SharedPacketArrival.senderName`, so an
    /// unsigned packet's stand-in reads "A friend" and never "Unsigned sender".
    public var shownName: String {
        isYours ? senderLabel : SharedPacketArrival.senderName(senderLabel) ?? Self.unnamedFriend
    }
}

extension MarginsControlCenter.Autoplay {
    /// The menu button's short word: "Autoplay Unheard".
    public var shortTitle: String {
        switch self {
        case .unheard: "Unheard"
        case .all: "All"
        case .none: "Off"
        }
    }
}
